// components/mcp/component.q — manifest (pure data, one definition per line)
//
// MCP interface: a Python MCP server (kdb-x-mcp-server/) that exposes the gateway to LLM clients
// as tools — kdbx_query / kdbx_meta / kdbx_run_q_sql_query over the structured API, and the
// search tools (kdbx_search, kdbx_search_tokens, kdbx_hybrid_search, kdbx_search_content,
// kdbx_list_indexes) only when the gateway exposes .api.searchVec (dual-mode attached) — with a
// live kdbx://schemas resource read from the deployment catalog. It embeds query text locally
// with the same model as the enrichment pipeline. Not a q process, so no role: scripts/mcp.sh runs it
// on the bash runner, compose.yaml (beside the included, rendered stack) on Compose, k8s/mcp.yaml on Helm.
// Nothing in q changes.
.comp.name:`mcp;
.comp.requires:enlist `$"query-api";
.comp.version:"0.1.0";
.comp.core:"2.0.0";
.comp.modules:`symbol$();

// Settings. scripts/mcp.sh derives the server's KDBX_* variables
// from them (KDBX_DB_PORT=$GW_PORT, KDBX_MCP_*=$MCP_*).
.comp.defaults[`MCP_HOST]:"127.0.0.1";               // HTTP bind address (0.0.0.0 for remote clients)
.comp.defaults[`MCP_PORT]:"8000";
.comp.defaults[`MCP_TRANSPORT]:"streamable-http";    // streamable-http | stdio
.comp.defaults[`MCP_LOG_LEVEL]:"INFO";
.comp.defaults[`MCP_SERVER_NAME]:"KDBX_MCP_Server";
.comp.defaults[`MCP_TOON_OUTPUT]:"1";                // 1 compact TOON tool output, 0 pretty JSON
.comp.defaults[`MCP_UV]:"uv";                        // the uv that manages kdb-x-mcp-server/.venv
.comp.defaults[`EMBED_DEVICE]:"cpu";                 // cpu | cuda (empty = cuda when torch sees a GPU)
