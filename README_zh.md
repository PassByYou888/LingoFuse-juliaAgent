# LingoFuse-juliaAgent

**Z-AgentHub** 统一 LingoFuse JSON 协议的官方 **Julia** 客户端。默认连接 `ipc:z_agenthub` / `ZAgentHub`，通过类型化 Julia 接口提供会话、聊天、工具、健康检查、能力清单与原始 API 调用。

- 语言：Julia 1.10+（已实测 1.13.1）
- 传输：内置 LingoFuse Julia 绑定与 C shim，走 IPC
- 协议：Z-AgentHub 1.1.x（22 APIs / 21 tools）
- 依赖：仅 JSON3 1.x

## 架构

```mermaid
flowchart LR
  App["Julia 应用"] --> Client["ZAgentHub.Client"]
  Client --> Opts["Options / token"]
  Client --> Transport["AbstractTransport"]
  Transport --> Real["LingoFuseTransport"]
  Real --> LF["LingoFuse IPC"]
  LF --> Hub["Z-AgentHub"]
  Hub --> Caps["会话 / 聊天 / 工具"]
  Client -. 单元测试 .-> Fake["FakeTransport"]
```

本客户端与 Pascal、C++、C#、TypeScript、Go、Rust、Java、Python、Ruby、Dart、Nim、Elixir 官方客户端使用完全相同的端点和 JSON 信封；多个语言客户端可以共享同一个 Hub 与同一份会话存储。

## 请求流程

```mermaid
sequenceDiagram
    participant App as Julia 应用
    participant C as ZAgentHub.Client
    participant T as LingoFuseTransport
    participant L as LingoFuse runtime
    participant H as Z-AgentHub
    App->>C: create_session(title, agent)
    C->>C: 注入 token 并构造 payload
    C->>T: transport_call(api, payload)
    T->>L: 写入 JSON + NUL 并调用 target
    L->>H: ipc:z_agenthub 请求
    H-->>L: JSON 信封 ok/data/error
    L-->>T: 原始响应字节
    T->>T: 按 NUL 截断并解析 JSON
    T-->>C: Dict 响应
    C->>C: 校验 ok 并解包 data
    C-->>App: Session 结构体
```

## 连接生命周期

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Connected: connect! (prepare_client + check_api)
    Connected --> Connected: call_raw / chat / 会话调用
    Connected --> Closed: close! (清理事件、退出、关闭)
    Closed --> [*]
```

## 环境要求

| 组件 | 要求 |
| --- | --- |
| Julia | 1.10 或更高（已实测 1.13.1） |
| 包依赖 | JSON3 1.x，由 Julia 包管理器安装 |
| 运行时 | LingoFuse x64 运行时 DLL 与内置 shim DLL |

构建脚本会从 `LF_JULIA`、`PATH` 和常见安装位置解析 Julia，从 `LF_BINARY` 或 `PATH` 解析运行时目录。仓库内置上游 Julia 绑定到 `src/`，并附带 `c_ext/real/lf_shim_real.dll`。

## 构建与测试

```powershell
.\build.ps1
.\test.ps1
```

`build.ps1` 会校验内置 shim、实例化 Julia 项目、加载 `ZAgentHub` 并检查探针 CLI；`test.ps1 -Clean` 会清理并重新构建后执行全部单元检查。

## 快速开始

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

启用鉴权时设置 token：

```julia
client = Client(Options(token="your-token"))
```

除非请求体已包含 `token` 字段，否则客户端会自动注入配置的 token。

## 客户端 API

| 能力 | Julia API | 验证 |
| --- | --- | --- |
| 服务发现 | `service_info` | 真实 IPC |
| 健康与能力清单 | `health`, `manifest` | 真实 IPC |
| 工具目录 | `tools` | 真实 IPC |
| 会话生命周期 | `create_session`, `list_sessions` | 真实 IPC |
| 会话读取与删除 | `get_session`, `delete_session` | 共享会话 |
| 聊天 | `chat`, `ChatOptions` | 单元测试 |
| 原始 API 调用 | `call_raw` | 单元测试 |
| Token 鉴权 | `Options.token` | 单元测试 |
| 错误模型 | `APIError` | 单元测试 |

`APIError` 包含 `api`、`code`、`status`、`detail` 和 `payload`。业务响应会校验布尔字段 `ok` 并解包 `data`；`service_info` 直接返回服务对象。任务类型命名为 `AgentTask`，避免与 `Base.Task` 冲突。

## 探针

```powershell
julia --project=. --startup-file=no --threads=2 src/z_agenthub_probe.jl --title "Julia Probe" --keep-session
julia --project=. --startup-file=no --threads=2 src/z_agenthub_probe.jl --session sess_xxx --delete-session
```

支持参数：`--endpoint`、`--app`、`--token`、`--timeout`、`--session`、`--title`、`--keep-session`、`--delete-session`、`--chat`、`--help`。

环境变量默认值：`Z_AGENTHUB_ENDPOINT`、`Z_AGENTHUB_APP`、`Z_AGENTHUB_TOKEN`、`Z_AGENTHUB_SESSION`。请确保 LingoFuse 运行时目录位于 `PATH` 中，或通过脚本配合 `LF_BINARY` 运行。

## 互通验证

- 78 项单元断言全部通过（使用 `FakeTransport`）。
- 真实 IPC 连接 Z-AgentHub 1.1.1：22 APIs、21 tools、`health_ok = true`。
- 探针会话 `sess_8e7e79417be8` 完成创建、读取、列出与删除。
- 共享会话 `sess_e65ce1cde45e`：Julia 创建 → Go 加入并读取 → Julia 读取并删除。

官方客户端已覆盖 Pascal v1/v3、C++、C#/.NET、TypeScript、Go、Rust、Java、Python、Ruby、Dart、Nim、Elixir、Julia。

## 目录结构

```text
LingoFuse-juliaAgent/
├─ Project.toml / Manifest.toml  Julia 包元数据
├─ src/ZAgentHub.jl              客户端、错误与传输类型
├─ src/z_agenthub_probe.jl       互通探针 CLI
├─ src/LingoFuse.jl              内置 LingoFuse Julia 绑定
├─ c_ext/                        shim 源码与预编译 DLL
├─ test/runtests.jl              无第三方依赖单元测试
├─ build.ps1                     解析工具链并验证包
├─ test.ps1                      构建并运行单元测试
└─ README.md / README_zh.md
```

## 说明与边界

- 已在 Windows x64、Julia 1.13.1、JSON3 1.14.4 与 Z-AgentHub 1.1.1 上验证。
- Linux 与 macOS 未实测；其他平台需要对应的 LingoFuse 动态库并重新编译 shim。
- 客户端不负责启动 Hub，请先启动 Z-AgentHub 并保证运行时 DLL 可被加载。
- `chat` 要求响应包含任务 ID，缺失时会抛出 `APIError`。
- 预编译 shim 面向 Windows x64；其他工具链请从 `c_ext/real` 重新构建。

## 许可证

MIT