# LingoFuse-juliaAgent

> **Z-series open-source navigation**: this project is part of the Z-series open-source ecosystem. Project entry [github.com/PassByYou888/Z-AgentHub](https://github.com/PassByYou888/Z-AgentHub) · Capability and download overview [zpascal.net](https://zpascal.net/) · Desktop workbench [Z-Studio](https://zpascal.net/zstudio.html) · GitHub [@PassByYou888](https://github.com/PassByYou888) · Feedback [Issues](https://github.com/PassByYou888/LingoFuse-juliaAgent/issues)

> Chinese version: [readme_zh.md](readme_zh.md) | English version: [readme.md](readme.md)

Official **Julia** client for the unified **Z-AgentHub** LingoFuse JSON protocol. It connects to `ipc:z_agenthub` / `ZAgentHub` and exposes sessions, chat, tools, health, manifest and raw API calls through typed Julia interfaces.

- Language: Julia 1.10+ (1.13.1 verified)
- Transport: LingoFuse IPC through the vendored Julia binding and C shim
- Protocol: Z-AgentHub 1.1.x (22 APIs / 21 tools)
- Dependency: JSON3 1.x only

<!-- z-agenthub-language-fit-start -->

## Julia: give researchers their hypotheses back

A researcher should spend the day testing models, not stitching CSV loaders, solver flags and plot settings together. Julia already makes the numerical work expressive; this client lets an Agent call that work while the researcher keeps ownership of the method.

### Research task: manual glue vs. Julia plus Hub

| Research step | Manual glue today | Julia client + Hub |
| --- | --- | --- |
| Load and clean data | Ad-hoc scripts per study | Tool wraps the loader |
| Run a parameter sweep | Hand-edited run scripts | Agent plans variants and runs |
| Explain a result | Copy plots into slides | Session keeps code and charts |

### What the Agent adds to a Julia workflow

- Keep numerical models, solvers and plotting in Julia; expose chosen functions as tools and let Z-AgentHub plan experiments around them.
- Ask for a comparison in natural language, then inspect the solver settings, data slice and chart that produced the answer.
- Start a long computation in one session and continue the interpretation from a notebook, terminal or another language client.

### From a research question to a reproducible result

```mermaid
flowchart TD
    Question["Research question"] --> Hub["Z-AgentHub experiment plan"]
    Hub --> Tool["Julia tool provider"]
    Tool --> Data["Load and validate data"]
    Data --> Solve["Run model or simulation"]
    Solve --> Plot["Generate chart and metrics"]
    Plot --> Report["Reproducible result"]
    Report --> Hub
    Hub --> Researcher["Researcher reviews method"]
```

### Where the research day disappears

- JIT startup and repeated compilation make exploratory loops feel slow when every small script restarts the environment.
- Multiple dispatch and a rich type system are powerful, but package environments can conflict across projects.
- Deployment and web integration are weaker than the numerical core, so sharing a live experiment often becomes manual work.

Z-AgentHub owns planning, session state and model access; Julia owns the math, solvers and charts. This repository is the typed Julia client, transport and probe that connect them.

---

## Architecture

```mermaid
flowchart LR
  App["Julia application"] --> Client["ZAgentHub.Client"]
  Client --> Opts["Options / token"]
  Client --> Transport["AbstractTransport"]
  Transport --> Real["LingoFuseTransport"]
  Real --> LF["LingoFuse IPC"]
  LF --> Hub["Z-AgentHub"]
  Hub --> Caps["Sessions / Chat / Tools"]
  Client -. unit tests .-> Fake["FakeTransport"]
```

The client talks to the same endpoint and JSON envelopes as the Pascal, C++, C#, TypeScript, Go, Rust, Java, Python, Ruby, Dart, Nim and Elixir clients, so any number of language clients can share one hub and one session store.

## Request flow

```mermaid
sequenceDiagram
    participant App as Julia app
    participant C as ZAgentHub.Client
    participant T as LingoFuseTransport
    participant L as LingoFuse runtime
    participant H as Z-AgentHub
    App->>C: create_session(title, agent)
    C->>C: inject token and build payload
    C->>T: transport_call(api, payload)
    T->>L: write JSON + NUL and call target
    L->>H: ipc:z_agenthub request
    H-->>L: JSON envelope ok/data/error
    L-->>T: raw response bytes
    T->>T: truncate at NUL and decode JSON
    T-->>C: Dict response
    C->>C: validate ok and unwrap data
    C-->>App: Session struct
```

## Connection lifecycle

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Connected: connect! (prepare_client + check_api)
    Connected --> Connected: call_raw / chat / session calls
    Connected --> Closed: close! (clear events, exit, shutdown)
    Closed --> [*]
```

## Requirements

| Component | Requirement |
| --- | --- |
| Julia | 1.10 or newer (1.13.1 verified) |
| Package | JSON3 1.x via Julia package manager |
| Runtime | LingoFuse x64 DLLs and bundled shim DLL |

The build script resolves Julia from `LF_JULIA`, `PATH`, and common install locations, and resolves the runtime from `LF_BINARY` or `PATH`. The repository vendors the upstream Julia binding in `src/` and ships `c_ext/real/lf_shim_real.dll`.

## Build and test

```powershell
.\build.ps1
.\test.ps1
```

`build.ps1` verifies the bundled shim, instantiates the Julia project, loads `ZAgentHub`, and checks the probe CLI. `test.ps1 -Clean` rebuilds and runs all unit checks.

## Quick start

```julia
using ZAgentHub

client = Client(Options())
try
    connect!(client)

    info = service_info(client)
    health_info = health(client)
    tools_info = tools(client)

    session = create_session(client, "julia demo", "default")
    loaded = get_session(client, session.id)

    reply = chat(client, "hello"; session_id=session.id)
    println(reply.answer)

    delete_session(client, session.id)
finally
    close!(client)
end
```

Set a token when authentication is enabled:

```julia
client = Client(Options(token="your-token"))
```

The configured token is added to every request unless the payload already contains a `token` field.

## Client API

| Capability | Julia API | Verified |
| --- | --- | --- |
| Service discovery | `service_info` | Real IPC |
| Health and manifest | `health`, `manifest` | Real IPC |
| Tool catalog | `tools` | Real IPC |
| Session lifecycle | `create_session`, `list_sessions` | Real IPC |
| Session lookup | `get_session`, `delete_session` | Shared session |
| Chat | `chat`, `ChatOptions` | Unit tests |
| Raw API call | `call_raw` | Unit tests |
| Token auth | `Options.token` | Unit tests |
| Error model | `APIError` | Unit tests |

`APIError` carries `api`, `code`, `status`, `detail` and `payload`. Business envelopes are checked for a boolean `ok` and unwrapped from `data`; `service_info` returns the direct service object. `AgentTask` is used as the task type name to avoid a collision with `Base.Task`.

## Probe

```powershell
julia --project=. --startup-file=no --threads=2 src/z_agenthub_probe.jl --title "Julia Probe" --keep-session
julia --project=. --startup-file=no --threads=2 src/z_agenthub_probe.jl --session sess_xxx --delete-session
```

Supported flags: `--endpoint`, `--app`, `--token`, `--timeout`, `--session`, `--title`, `--keep-session`, `--delete-session`, `--chat`, `--help`.

Environment defaults: `Z_AGENTHUB_ENDPOINT`, `Z_AGENTHUB_APP`, `Z_AGENTHUB_TOKEN`, `Z_AGENTHUB_SESSION`. Ensure the LingoFuse runtime directory is present in `PATH` or run through the scripts with `LF_BINARY`.

## Verified interoperability

- 78 unit assertions pass using `FakeTransport`.
- Real IPC against Z-AgentHub 1.1.1 returns 22 APIs, 21 tools and `health_ok = true`.
- Probe session `sess_8e7e79417be8` completed create, read, list and delete.
- Shared session `sess_e65ce1cde45e` was created by Julia, joined and read by Go, then read and deleted by Julia.

Official client repositories now cover Pascal v1/v3, C++, C#/.NET, TypeScript, Go, Rust, Java, Python, Ruby, Dart, Nim, Elixir and Julia.

## Project layout

```text
LingoFuse-juliaAgent/
├─ Project.toml / Manifest.toml  Julia package metadata
├─ src/ZAgentHub.jl              Client, error and transport types
├─ src/z_agenthub_probe.jl       Interoperability probe CLI
├─ src/LingoFuse.jl              Vendored LingoFuse Julia binding
├─ c_ext/                        Shim sources and prebuilt DLL
├─ test/runtests.jl              Dependency-free unit tests
├─ build.ps1                     Resolve tools and verify package
├─ test.ps1                      Build and run unit tests
└─ README.md / README_zh.md
```

## Notes and boundaries

- Verified on Windows x64 with Julia 1.13.1, JSON3 1.14.4 and Z-AgentHub 1.1.1.
- Linux and macOS were not tested; another platform needs a matching LingoFuse shared library and shim rebuild.
- The client does not spawn a hub; start Z-AgentHub first and make sure its runtime DLLs are reachable.
- `chat` requires a task id in the response and raises `APIError` when it is missing.
- The prebuilt shim targets Windows x64; rebuild it from `c_ext/real` for other toolchains.

## License

MIT

## Licensing and legal risk self-assessment checklist

> This checklist is an engineering self-assessment. It is not legal advice and does not warrant clean title; read the root `LICENSE`, `THIRD_PARTY_NOTICES.md` and `LICENSES/` before use or distribution.

- **Root license**: MIT (see the root `LICENSE`); third-party components (if any) retain their own licenses.
- **Source redistribution**: keep the root `LICENSE`, copyright notices, source-file headers and third-party license notices; when modifying third-party files, keep the original notices and state the changes.
- **Binary and model distribution**: ship this repository's license and third-party notices with the package; if Release assets contain third-party libraries or models, attach their full license texts and attribution as required upstream.
- **Commercial / closed-source distribution**: you may use the original parts after retaining the copyright and license notices; if GPL/LGPL/proprietary third-party files are included, check their obligations item by item and replace them or obtain a license first.
- **Patents and standards**: where codecs, algorithms, models or industry standards are involved, the repository license grants no patent license; perform your own FTO / patent assessment before commercial distribution.
- **No warranty**: the software is provided "as is", without warranties of merchantability, fitness for a particular purpose or non-infringement; use at your own risk.
- **Conclusion**: if you cannot accept any residual risk above, replace the relevant components, obtain a license, or stop using or distributing the project.
