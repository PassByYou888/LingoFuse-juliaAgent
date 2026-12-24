using Test
using ZAgentHub
import ZAgentHub: transport_call, close_transport!

mutable struct FakeTransport <: ZAgentHub.AbstractTransport
    handler::Function
    calls::Vector{NamedTuple}
    closed::Bool
end

FakeTransport(handler::Function) = FakeTransport(handler, NamedTuple[], false)

function transport_call(tr::FakeTransport, api::String,
                        payload::Dict{String,Any}, timeout_ms::Int)
    push!(tr.calls, (api=api, payload=copy(payload), timeout_ms=timeout_ms))
    return tr.handler(api, payload)
end

close_transport!(tr::FakeTransport) = (tr.closed = true)

function fake_client(handler::Function; token::String="", timeout_ms::Int=10000)
    opts = Options(token=token, timeout_ms=timeout_ms)
    tr = FakeTransport(handler)
    return Client(opts, tr), tr
end

function caught(f::Function)
    try
        f()
        return nothing
    catch err
        return err
    end
end

@testset "ZAgentHub Julia client" begin
    @testset "options normalize defaults and whitespace" begin
        defaults = Options()
        @test defaults.endpoint == "ipc:z_agenthub"
        @test defaults.app_name == "ZAgentHub"
        @test defaults.timeout_ms == 10000
        @test defaults.token == ""

        custom = Options(endpoint="  ipc:custom  ", app_name="  DemoApp ",
                         timeout_ms=2500, token="  tok  ")
        @test custom.endpoint == "ipc:custom"
        @test custom.app_name == "DemoApp"
        @test custom.timeout_ms == 2500
        @test custom.token == "tok"

        fallback = Options(endpoint="  ", app_name="", timeout_ms=0, token="  ")
        @test fallback.endpoint == "ipc:z_agenthub"
        @test fallback.app_name == "ZAgentHub"
        @test fallback.timeout_ms == 10000
        @test fallback.token == ""
    end

    @testset "service_info returns direct object without envelope" begin
        client, tr = fake_client() do api, payload
            @test api == "service_info"
            @test !haskey(payload, "token")
            return Dict{String,Any}("name" => "Z-AgentHub", "version" => "1.1.1",
                                    "apis" => Any["service_info", "health"])
        end
        info = service_info(client)
        @test info["name"] == "Z-AgentHub"
        @test info["version"] == "1.1.1"
        @test length(info["apis"]) == 2
        @test length(tr.calls) == 1
        @test tr.calls[1].timeout_ms == 10000
    end

    @testset "profile methods unwrap data and inject configured token" begin
        client, tr = fake_client(token="secret") do api, payload
            @test payload["token"] == "secret"
            if api == "health"
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("ok" => true, "status" => "healthy"))
            elseif api == "manifest"
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("kind" => "z-agenthub"))
            elseif api == "tools"
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("tools" => Any[Dict("name" => "echo")]))
            end
            return Dict{String,Any}("ok" => false, "error" => "unexpected")
        end
        @test health(client)["status"] == "healthy"
        @test manifest(client)["kind"] == "z-agenthub"
        @test length(tools(client)["tools"]) == 1
        @test length(tr.calls) == 3
    end

    @testset "caller supplied token wins over configured token" begin
        client, tr = fake_client(token="secret") do api, payload
            return Dict{String,Any}("ok" => true, "data" => Dict{String,Any}())
        end
        call_raw(client, "health", Dict{String,Any}("token" => "caller"))
        @test tr.calls[1].payload["token"] == "caller"
    end

    @testset "api envelope failure maps to APIError" begin
        client, _ = fake_client() do api, payload
            return Dict{String,Any}("ok" => false, "status" => 404,
                                    "error" => "session not found")
        end
        err = caught(() -> get_session(client, "missing"))
        @test err isa APIError
        @test err.api == "get_session"
        @test err.code == "API_ERROR"
        @test err.status == 404
        @test err.detail == "session not found"
        @test err.payload isa Dict
        @test occursin("agenthub: session not found", sprint(showerror, err))
    end

    @testset "missing ok field maps to INVALID_RESPONSE" begin
        client, _ = fake_client((api, payload) -> Dict{String,Any}("status" => 200))
        err = caught(() -> get_session(client, "s1"))
        @test err isa APIError
        @test err.code == "INVALID_RESPONSE"
        @test err.api == "get_session"
    end

    @testset "session lifecycle and list defaults" begin
        sessions = Dict(
            "s1" => Dict{String,Any}("id" => "s1", "title" => "First", "agent" => "default",
                                     "created_at" => "t1", "updated_at" => "t2",
                                     "messages" => Any[]),
        )
        client, tr = fake_client() do api, payload
            if api == "create_session"
                @test payload["title"] == "Julia Session"
                @test payload["agent"] == "default"
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("session" => sessions["s1"]))
            elseif api == "get_session"
                @test payload["session_id"] == "s1"
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("session" => sessions["s1"]))
            elseif api == "list_sessions"
                @test payload["limit"] == 100
                return Dict{String,Any}("ok" => true,
                                        "data" => Dict{String,Any}("sessions" => Any[sessions["s1"]], "count" => 0))
            elseif api == "delete_session"
                @test payload["session_id"] == "s1"
                return Dict{String,Any}("ok" => true, "data" => Dict{String,Any}())
            end
            return Dict{String,Any}("ok" => false, "error" => "unexpected")
        end
        created = create_session(client, "Julia Session")
        @test created.id == "s1"
        @test created.title == "First"
        fetched = get_session(client, "s1")
        @test fetched.agent == "default"
        listed = list_sessions(client; limit=100)
        @test listed.count == 1
        @test length(listed.sessions) == 1
        @test listed.sessions[1].id == "s1"
        @test delete_session(client, "s1") === nothing
        @test [call.api for call in tr.calls] ==
              ["create_session", "get_session", "list_sessions", "delete_session"]
    end

    @testset "list_sessions omits limit when not requested" begin
        client, tr = fake_client((api, payload) -> Dict{String,Any}(
            "ok" => true, "data" => Dict{String,Any}("sessions" => Any[], "count" => 0)))
        listed = list_sessions(client)
        @test listed.count == 0
        @test !haskey(tr.calls[1].payload, "limit")
    end

    @testset "chat waits by default and reads nested answer" begin
        client, tr = fake_client() do api, payload
            @test api == "chat"
            @test payload["message"] == "hello"
            @test payload["wait"] == true
            @test payload["session_id"] == "s1"
            return Dict{String,Any}("ok" => true,
                "data" => Dict{String,Any}(
                    "session_id" => "s1",
                    "task_id" => "task-1",
                    "task" => Dict{String,Any}(
                        "id" => "task-1",
                        "status" => "completed",
                        "result" => Dict{String,Any}("answer" => "42"),
                        "error" => "",
                        "answer" => "")))
        end
        result = chat(client, "hello"; session_id="s1")
        @test result.session_id == "s1"
        @test result.task_id == "task-1"
        @test result.task.status == "completed"
        @test result.answer == "42"
        @test length(tr.calls) == 1
    end

    @testset "chat falls back to top-level task answer" begin
        client, _ = fake_client((api, payload) -> Dict{String,Any}(
            "ok" => true,
            "data" => Dict{String,Any}(
                "task" => Dict{String,Any}(
                    "id" => "task-2",
                    "status" => "completed",
                    "result" => Dict{String,Any}(),
                    "answer" => "from top level"))))
        result = chat(client, "hello"; wait=false)
        @test result.task_id == "task-2"
        @test result.answer == "from top level"
    end

    @testset "chat rejects a task without an id" begin
        client, _ = fake_client((api, payload) -> Dict{String,Any}(
            "ok" => true,
            "data" => Dict{String,Any}("session_id" => "s1",
                                       "task" => Dict{String,Any}())))
        err = caught(() -> chat(client, "hello"))
        @test err isa APIError
        @test err.code == "INVALID_RESPONSE"
        @test err.api == "chat"
    end

    @testset "transport APIError is preserved" begin
        client, _ = fake_client() do api, payload
            throw(APIError(api=api, code="CALL_TIMEOUT", detail="timed out"))
        end
        err = caught(() -> health(client))
        @test err isa APIError
        @test err.code == "CALL_TIMEOUT"
        @test err.api == "health"
        @test err.detail == "timed out"
    end

    @testset "empty api name is rejected before transport" begin
        client, tr = fake_client((api, payload) -> Dict{String,Any}("ok" => true))
        err = caught(() -> call_raw(client, "   "))
        @test err isa APIError
        @test err.code == "INVALID_ARGUMENT"
        @test isempty(tr.calls)
    end

    @testset "close is idempotent and clears transport" begin
        client, tr = fake_client((api, payload) -> Dict{String,Any}("ok" => true))
        @test connect!(client) === tr
        @test close!(client) === nothing
        @test tr.closed
        @test client.transport === nothing
        @test close!(client) === nothing
    end
end