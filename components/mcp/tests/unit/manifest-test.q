// components/mcp/tests/unit/manifest-test.q — the mcp component's q-side contract. The MCP
// server is Python (kdb-x-mcp-server/), so the component's q surface is its manifest and
// scripts/mcp.sh, which runs the server outside the stack: this suite pins that the manifest
// declares no q role or extension and depends on query-api, that its MCP_* settings and
// EMBED_DEVICE are .comp.defaults with sane values, that scripts/mcp.sh derives the KDBX_* server
// settings from the composed environment, and that the Python project is where the manifest says.
// Run through: q tests/unit/run-unit.q -suite mcp -q
root:.ut.home,"/components/mcp";
rd:{[f] read0 hsym `$root,"/",f};
// the manifest is loaded as the resolver loads it (core/scripts/resolve.q, .res.loadc): .comp.* reset,
// .comp.dir set, .res.when defined, then \l
.ut.loadDefs["core/scripts/resolve.q"; `.res.s`.res.strs`.res.when];
.comp.name:`; .comp.core:.comp.version:""; .comp.requires:.comp.modules:`symbol$();
.comp.catalog:.comp.schemas:.comp.common:(); .comp.roles:.comp.extend:();
.comp.defaults:(enlist `)!enlist (::); .comp.serviceDefaults:(`symbol$())!();
.comp.dir:"$RA_HOME/components/mcp";
system "l ",root,"/component.q";
D:(key[.comp.defaults] except `)#.comp.defaults;
settings:`MCP_HOST`MCP_PORT`MCP_TRANSPORT`MCP_LOG_LEVEL`MCP_SERVER_NAME`MCP_TOON_OUTPUT`MCP_UV`EMBED_DEVICE;

.ut.feature "manifest";
.ut.match["name"; {.comp.name}; `mcp];
.ut.match["requires query-api (the tools call .api.*)"; {(),.comp.requires}; enlist `$"query-api"];
.ut.match["no q role, no extension, no catalog file: the stack does not start the MCP server"; {(.comp.roles;.comp.extend;.comp.catalog)}; (();();())];
.ut.match["no KDB-X modules"; {.comp.modules}; `symbol$()];
.ut.match["core contract major 2"; {first "." vs .comp.core}; enlist "2"];
.ut.match["no service defaults (the container image sets its own)"; {.comp.serviceDefaults}; (`symbol$())!()];

.ut.feature "settings (.comp.defaults)";
.ut.match["the defaults are exactly the MCP_* settings and EMBED_DEVICE"; {asc key D}; asc settings];
.ut.true["every default is a plain string, nothing computed (a one-char value is a char atom, which the resolver allows)"; {all (type each value D) in -10 10h}];
.ut.match["the transport default is one the server accepts"; {D`MCP_TRANSPORT}; "streamable-http"];
.ut.true["the port default is numeric"; {not null "J"$D`MCP_PORT}];
.ut.match["the bind address defaults to loopback"; {D`MCP_HOST}; "127.0.0.1"];
.ut.match["EMBED_DEVICE defaults to cpu"; {D`EMBED_DEVICE}; "cpu"];
.ut.true["every MCP_* setting is read by scripts/mcp.sh"; {s:rd "scripts/mcp.sh"; all {[s;v] any .ut.like[;"*${",v,"*"] each s}[s] each string settings except `EMBED_DEVICE}];

.ut.feature "scripts and server";
.ut.true["scripts/mcp.sh exists"; {not ()~key hsym `$root,"/scripts/mcp.sh"}];
.ut.true["mcp.sh reads the installed stack's settings (stack.sh env)"; {any .ut.like[;"*stack.sh\" env*"] each rd "scripts/mcp.sh"}];
.ut.true["mcp.sh refuses a stack that does not attach mcp (no MCP_PORT)"; {any .ut.like[;"*does not attach mcp*"] each rd "scripts/mcp.sh"}];
.ut.true["mcp.sh derives the server's DB port from the gateway port"; {any .ut.like[;"*KDBX_DB_PORT*GW_PORT*"] each rd "scripts/mcp.sh"}];
.ut.true["mcp.sh passes the MCP_* settings through as KDBX_MCP_*"; {any .ut.like[;"*KDBX_MCP_*MCP_*"] each rd "scripts/mcp.sh"}];
.ut.true["the Python project is vendored at kdb-x-mcp-server/"; {all not ()~/:key each hsym each `$(root,"/kdb-x-mcp-server/"),/:("pyproject.toml";"src/mcp_server")}];
.ut.true["the README documents the search tools gate on dual-mode"; {any (rd "README.md") like "*dual-mode*"}];
