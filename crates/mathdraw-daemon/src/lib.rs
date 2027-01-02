/// Core MessagePack handshake shared by the daemon and the CLI.
pub const CORE_RPC_VERSION: u32 = 15;

/// Options accepted by both daemon entry points.
pub const DAEMON_OPTIONS: &str =
    "[--socket PATH] [--max-cache-mb N] [--max-transform-mb N] [--cas-timeout-ms N] [--cas-adapter /PATH]";
