module ZAgentHub

include("LingoFuse.jl")
using JSON3

export Options, APIError, Session, SessionList, AgentTask, ChatOptions, ChatResult
export Client, DEFAULT_ENDPOINT, DEFAULT_APP_NAME, DEFAULT_TIMEOUT_MS
export options, connect!, close!, call_raw, service_info, health, manifest, tools
export create_session, list_sessions, get_session, delete_session, chat, extract_answer

const DEFAULT_ENDPOINT = "ipc:z_agenthub"
const DEFAULT_APP_NAME = "ZAgentHub"
const DEFAULT_TIMEOUT_MS = 10000

_str(v) = v === nothing ? "" : (v isa AbstractString ? String(v) : string(v))
_trim(v) = String(strip(_str(v)))
_to_int(v) = v isa Bool ? (v ? 1 : 0) : (v isa Number ? Int(floor(v)) : (v === nothing ? 0 : something(tryparse(Int, _str(v)), 0)))
_plain_dict(d) = d isa AbstractDict ? Dict{String,Any}(String(k) => v for (k, v) in d) : nothing

struct Options
    endpoint::String
    app_name::String
    timeout_ms::Int
    token::String
end

function Options(; endpoint::AbstractString=DEFAULT_ENDPOINT,
                   app_name::AbstractString=DEFAULT_APP_NAME,
                   timeout_ms::Integer=DEFAULT_TIMEOUT_MS,
                   token::AbstractString="")
    ep = _trim(endpoint)
    isempty(ep) && (ep = DEFAULT_ENDPOINT)
    app = _trim(app_name)
    isempty(app) && (app = DEFAULT_APP_NAME)
    tm = Int(timeout_ms)
    tm <= 0 && (tm = DEFAULT_TIMEOUT_MS)
    return Options(ep, app, tm, _trim(token))
end

struct APIError <: Exception
    api::String
    code::String
    status::Int
    detail::String
    payload::Any
end

APIError(; api::AbstractString="", code::AbstractString="", status::Integer=0,
         detail::AbstractString="", payload=nothing) =
    APIError(String(api), String(code), Int(status), String(detail), payload)

function Base.showerror(io::IO, e::APIError)
    parts = String[]
    !isempty(e.api) && push!(parts, "API " * e.api)
    !isempty(e.code) && push!(parts, "code " * e.code)
    e.status != 0 && push!(parts, "status " * string(e.status))
    detail = isempty(e.detail) ? "request failed" : e.detail
    suffix = isempty(parts) ? "" : " (" * join(parts, ", ") * ")"
    print(io, "agenthub: ", detail, suffix)
end

struct Session
    id::String
    title::String
    agent::String
    created_at::String
    updated_at::String
    messages::Vector{Any}
end

function Session(d::AbstractDict)
    msgs = get(d, "messages", nothing)
    messages = msgs isa AbstractVector ? Any[msgs...] : Any[]
    return Session(_trim(get(d, "id", "")),
                   _trim(get(d, "title", "")),
                   _trim(get(d, "agent", "")),
                   _trim(get(d, "created_at", "")),
                   _trim(get(d, "updated_at", "")),
                   messages)
end

struct SessionList
    sessions::Vector{Session}
    count::Int
end

struct AgentTask
    id::String
    status::String
    result::Dict{String,Any}
    error::String
    answer::String
end

function AgentTask(d::AbstractDict)
    res = get(d, "result", nothing)
    result = res isa AbstractDict ? Dict{String,Any}(String(k) => v for (k, v) in res) : Dict{String,Any}()
    return AgentTask(_trim(get(d, "id", "")),
                     _trim(get(d, "status", "")),
                     result,
                     _trim(get(d, "error", "")),
                     _trim(get(d, "answer", "")))
end

struct ChatOptions
    session_id::String
    agent::String
    wait::Bool
end

ChatOptions(; session_id::AbstractString="", agent::AbstractString="", wait::Bool=true) =
    ChatOptions(_trim(session_id), _trim(agent), wait)

struct ChatResult
    session_id::String
    task_id::String
    task::AgentTask
    answer::String
end

abstract type AbstractTransport end
function transport_call end
function close_transport! end

mutable struct LingoFuseTransport <: AbstractTransport
    target::Any
    timeout_ms::Int
    app_name::String
    closed::Bool
end

function _drop_connection()
    for fn in (LingoFuse.clear_network_event, LingoFuse.exit_main_thread, LingoFuse.shutdown)
        try
            fn()
        catch
        end
    end
    return nothing
end

function LingoFuseTransport(opts::Options)
    try
        # ConsoleOutput first keeps the runtime option echo off stdout.
        LingoFuse.set_option("ConsoleOutput", "False")
        LingoFuse.set_option("Quiet", "True")
        LingoFuse.set_option("Wait_Connection_ReadyOk", "True")
        LingoFuse.set_option("Overlap_Connection", "True")
        LingoFuse.set_option("Wait_Connection_Timeout", string(opts.timeout_ms))
        LingoFuse.reset_prepare()
        tag = LingoFuse.prepare_client(opts.endpoint, nothing)
        tag == 1 || throw(APIError(api="connect", code="CONNECT_FAILED",
                                   detail="prepare_client returned " * string(tag)))
        ready = LingoFuse.prepare_done()
        ready == 1 || throw(APIError(api="connect", code="CONNECT_FAILED",
                                     detail="prepare_done returned " * string(ready)))

        deadline = time() + opts.timeout_ms / 1000.0
        visible = false
        while time() < deadline
            if LingoFuse.check_api(opts.app_name, "service_info")
                visible = true
                break
            end
            sleep(0.05)
        end
        visible || throw(APIError(api="connect", code="CONNECT_TIMEOUT",
                                  detail="app " * opts.app_name * " did not expose service_info in time"))

        target = try
            LingoFuse.app_target(opts.app_name; timeout_ms=opts.timeout_ms)
        catch err
            throw(APIError(api="connect", code="CONNECT_FAILED", detail=sprint(showerror, err)))
        end
        return LingoFuseTransport(target, opts.timeout_ms, opts.app_name, false)
    catch err
        _drop_connection()
        err isa APIError && rethrow()
        throw(APIError(api="connect", code="CONNECT_FAILED", detail=sprint(showerror, err)))
    end
end

function _decode_response(api::String, raw::Vector{UInt8})
    nul = findfirst(==(0x00), raw)
    data = nul === nothing ? raw : raw[1:(nul - 1)]
    isempty(data) && throw(APIError(api=api, code="INVALID_RESPONSE",
                                    detail="API returned an empty response"))
    parsed = try
        JSON3.read(String(copy(data)))
    catch err
        throw(APIError(api=api, code="INVALID_RESPONSE",
                       detail="API returned invalid JSON: " * sprint(showerror, err)))
    end
    parsed isa JSON3.Object || throw(APIError(api=api, code="INVALID_RESPONSE",
                                              detail="API response is not a JSON object"))
    return LingoFuse.json_to_dict(parsed)
end

function transport_call(tr::LingoFuseTransport, api_name::String,
                        payload::Dict{String,Any}, timeout_ms::Int)
    tr.closed && throw(APIError(api=api_name, code="TRANSPORT_CLOSED", detail="client is closed"))
    tm = timeout_ms > 0 ? timeout_ms : tr.timeout_ms
    raw = try
        LingoFuse.call(tr.target, api_name,
                       dh -> LingoFuse.write_json!(dh, payload);
                       timeout_ms=tm)
    catch err
        if err isa LingoFuse.LingoFuseTimeoutError
            throw(APIError(api=api_name, code="CALL_TIMEOUT", detail=sprint(showerror, err)))
        end
        throw(APIError(api=api_name, code="CALL_FAILED", detail=sprint(showerror, err)))
    end
    return _decode_response(api_name, raw)
end

function close_transport!(tr::LingoFuseTransport)
    tr.closed && return nothing
    tr.closed = true
    _drop_connection()
    return nothing
end

mutable struct Client
    opts::Options
    transport::Union{Nothing,AbstractTransport}
    lock::ReentrantLock
end

Client(opts::Options=Options()) = Client(opts, nothing, ReentrantLock())
Client(opts::Options, tr::AbstractTransport) = Client(opts, tr, ReentrantLock())

options(c::Client) = c.opts

function connect!(c::Client)
    lock(c.lock) do
        if c.transport === nothing
            c.transport = LingoFuseTransport(c.opts)
        end
        return c.transport
    end
end

function close!(c::Client)
    tr = lock(c.lock) do
        current = c.transport
        c.transport = nothing
        return current
    end
    tr === nothing || close_transport!(tr)
    return nothing
end

function call_raw(c::Client, api_name::AbstractString,
                  payload::AbstractDict=Dict{String,Any}())
    api = _trim(api_name)
    isempty(api) && throw(APIError(code="INVALID_ARGUMENT", detail="api name must not be empty"))
    tr = connect!(c)
    request = Dict{String,Any}(String(k) => v for (k, v) in payload)
    if !isempty(c.opts.token) && !haskey(request, "token")
        request["token"] = c.opts.token
    end
    return transport_call(tr, api, request, c.opts.timeout_ms)
end

function _raise_envelope(api::String, raw::Dict{String,Any})
    status = _to_int(get(raw, "status", 0))
    detail = _trim(get(raw, "error", ""))
    isempty(detail) && (detail = "API " * api * " failed")
    throw(APIError(api=api, code="API_ERROR", status=status, detail=detail, payload=raw))
end

function request_data(c::Client, api::String, payload::AbstractDict=Dict{String,Any}())
    raw = call_raw(c, api, payload)
    ok = get(raw, "ok", nothing)
    ok isa Bool || throw(APIError(api=api, code="INVALID_RESPONSE",
                                  detail="response is missing the ok field", payload=raw))
    ok || _raise_envelope(api, raw)
    data = get(raw, "data", nothing)
    data === nothing && return Dict{String,Any}()
    data isa AbstractDict || throw(APIError(api=api, code="INVALID_RESPONSE",
                                            detail="data field is not a JSON object", payload=raw))
    return Dict{String,Any}(String(k) => v for (k, v) in data)
end

function service_info(c::Client)
    raw = call_raw(c, "service_info")
    ok = get(raw, "ok", nothing)
    if ok isa Bool && !ok
        _raise_envelope("service_info", raw)
    end
    return raw
end

health(c::Client) = request_data(c, "health")
manifest(c::Client) = request_data(c, "manifest")
tools(c::Client) = request_data(c, "tools")

function create_session(c::Client, title::AbstractString, agent::AbstractString="default")
    agent_name = _trim(agent)
    isempty(agent_name) && (agent_name = "default")
    data = request_data(c, "create_session",
                        Dict{String,Any}("title" => String(title), "agent" => agent_name))
    raw_session = get(data, "session", nothing)
    raw_session isa AbstractDict || throw(APIError(api="create_session", code="INVALID_RESPONSE",
                                                   detail="create_session response is missing session", payload=data))
    session = Session(raw_session)
    isempty(session.id) && throw(APIError(api="create_session", code="INVALID_RESPONSE",
                                          detail="create_session returned an empty session id", payload=data))
    return session
end

function list_sessions(c::Client; limit::Integer=0)
    payload = Dict{String,Any}()
    limit > 0 && (payload["limit"] = Int(limit))
    data = request_data(c, "list_sessions", payload)
    raw_list = get(data, "sessions", Any[])
    raw_list isa AbstractVector || throw(APIError(api="list_sessions", code="INVALID_RESPONSE",
                                                  detail="sessions field is not a JSON array", payload=data))
    sessions = Session[Session(item) for item in raw_list if item isa AbstractDict]
    count = _to_int(get(data, "count", length(sessions)))
    count == 0 && (count = length(sessions))
    return SessionList(sessions, count)
end

function get_session(c::Client, session_id::AbstractString)
    sid = String(session_id)
    data = request_data(c, "get_session", Dict{String,Any}("session_id" => sid))
    raw_session = get(data, "session", nothing)
    raw_session isa AbstractDict || throw(APIError(api="get_session", code="INVALID_RESPONSE",
                                                   detail="get_session response is missing session", payload=data))
    session = Session(raw_session)
    isempty(session.id) && throw(APIError(api="get_session", code="INVALID_RESPONSE",
                                          detail="get_session returned an empty session id", payload=data))
    return session
end

function delete_session(c::Client, session_id::AbstractString)
    request_data(c, "delete_session", Dict{String,Any}("session_id" => String(session_id)))
    return nothing
end

function extract_answer(task::AgentTask)
    if haskey(task.result, "answer") && task.result["answer"] isa AbstractString
        return String(task.result["answer"])
    end
    return task.answer
end

function chat(c::Client, message::AbstractString;
              session_id::AbstractString="", agent::AbstractString="", wait::Bool=true)
    payload = Dict{String,Any}("message" => String(message), "wait" => wait)
    sid = _trim(session_id)
    isempty(sid) || (payload["session_id"] = sid)
    agent_name = _trim(agent)
    isempty(agent_name) || (payload["agent"] = agent_name)

    data = request_data(c, "chat", payload)
    raw_task = get(data, "task", nothing)
    task = raw_task isa AbstractDict ? AgentTask(raw_task) : AgentTask("", "", Dict{String,Any}(), "", "")
    task_id = _trim(get(data, "task_id", ""))
    isempty(task_id) && (task_id = task.id)
    isempty(task_id) && throw(APIError(api="chat", code="INVALID_RESPONSE",
                                       detail="chat response is missing task_id", payload=data))
    result_session = _trim(get(data, "session_id", sid))
    return ChatResult(result_session, task_id, task, extract_answer(task))
end

end # module ZAgentHub