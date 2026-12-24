# z_agenthub_probe.jl -- interoperability probe for LingoFuse-juliaAgent.

using JSON3
using ZAgentHub

struct ProbeOptions
    endpoint::String
    app_name::String
    token::String
    timeout_ms::Int
    session_id::String
    title::String
    keep_session::Bool
    delete_session::Bool
    chat_message::String
    help::Bool
end

env_or(name::String, fallback::String) = begin
    value = strip(get(ENV, name, ""))
    isempty(value) ? fallback : String(value)
end

function parse_int_or(value::String, fallback::Int)
    parsed = tryparse(Int, value)
    return parsed === nothing ? fallback : parsed
end

function parse_args(argv::Vector{String})
    endpoint = env_or("Z_AGENTHUB_ENDPOINT", DEFAULT_ENDPOINT)
    app_name = env_or("Z_AGENTHUB_APP", DEFAULT_APP_NAME)
    token = env_or("Z_AGENTHUB_TOKEN", "")
    timeout_ms = 10000
    session_id = env_or("Z_AGENTHUB_SESSION", "")
    title = "julia-agent probe"
    keep_session = false
    delete_session = false
    chat_message = ""
    help = false

    i = 1
    while i <= length(argv)
        arg = argv[i]
        if arg == "--help" || arg == "-h"
            help = true
        elseif arg == "--keep-session"
            keep_session = true
        elseif arg == "--delete-session"
            delete_session = true
        elseif startswith(arg, "--")
            keyval = arg[3:end]
            eq = findfirst('=', keyval)
            if eq === nothing
                key = keyval
                value = ""
                if i >= length(argv)
                    throw(ArgumentError("missing value for --" * key))
                end
                i += 1
                value = argv[i]
            else
                key = keyval[1:(eq - 1)]
                value = keyval[(eq + 1):end]
            end
            if key == "endpoint"
                endpoint = value
            elseif key == "app"
                app_name = value
            elseif key == "token"
                token = value
            elseif key == "timeout"
                timeout_ms = parse_int_or(value, 0)
            elseif key == "session"
                session_id = value
            elseif key == "title"
                title = value
            elseif key == "chat"
                chat_message = value
            else
                throw(ArgumentError("unknown option --" * key))
            end
        else
            throw(ArgumentError("unexpected argument: " * arg))
        end
        i += 1
    end
    return ProbeOptions(endpoint, app_name, token, timeout_ms, session_id, title,
                        keep_session, delete_session, chat_message, help)
end

function usage()
    println(stderr, "Usage: z_agenthub_probe [--endpoint ADDR] [--app APP] [--token TOKEN]")
    println(stderr, "  [--timeout MS] [--session ID] [--title TEXT] [--keep-session]")
    println(stderr, "  [--chat MESSAGE] [--delete-session]")
end

function run_probe(opts::ProbeOptions)
    client = Client(Options(endpoint=opts.endpoint, app_name=opts.app_name,
                            timeout_ms=opts.timeout_ms, token=opts.token))
    try
        connect!(client)
        info = service_info(client)
        health_info = health(client)
        manifest_info = manifest(client)
        tools_info = tools(client)

        session_id = strip(opts.session_id)
        created_here = false
        if isempty(session_id)
            created = create_session(client, opts.title, "default")
            session_id = created.id
            created_here = true
        end

        session = get_session(client, session_id)
        listed = list_sessions(client; limit=100)
        list_contains = any(item.id == session_id for item in listed.sessions)

        result = Dict{String,Any}(
            "language" => "julia",
            "client" => "LingoFuse-juliaAgent",
            "endpoint" => opts.endpoint,
            "app" => opts.app_name,
            "service" => string(get(info, "name", "")),
            "version" => string(get(info, "version", "")),
            "app_name" => string(get(info, "app_name", "")),
            "apis_count" => length(get(info, "apis", Any[])),
            "health_ok" => get(health_info, "ok", false) === true,
            "manifest_kind" => string(get(manifest_info, "kind", "")),
            "tools_count" => length(get(tools_info, "tools", Any[])),
            "session_id" => session.id,
            "session_title" => session.title,
            "session_ok" => session.id == session_id,
            "list_count" => listed.count,
            "list_contains_session" => list_contains,
            "roundtrip" => true,
        )

        if !isempty(strip(opts.chat_message))
            try
                chat_result = chat(client, opts.chat_message;
                                   session_id=session_id, wait=true)
                result["chat_ok"] = true
                result["chat_task_id"] = chat_result.task_id
                result["chat_answer"] = chat_result.answer
            catch err
                result["chat_ok"] = false
                result["chat_error"] = sprint(showerror, err)
            end
        end

        if (created_here && !opts.keep_session) || opts.delete_session
            delete_session(client, session_id)
            result["session_deleted"] = true
        end

        println(JSON3.write(result))
    finally
        close!(client)
    end
end

function main(argv::Vector{String})
    try
        opts = parse_args(argv)
        if opts.help
            usage()
            return 0
        end
        run_probe(opts)
        return 0
    catch err
        if err isa APIError
            println(stderr, "[julia-agent probe] ERROR: ", err.detail,
                    " (code=", err.code, ", api=", err.api, ")")
            return 1
        end
        println(stderr, "[julia-agent probe] ERROR: ", sprint(showerror, err))
        return 2
    end
end

exit(main(ARGS))