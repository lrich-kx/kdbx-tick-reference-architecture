// @kind script
// @name components/intraday-writedown/src/idb.q
// @fileoverview The intraday database. It loads the int-partitions the writedown RDB has flushed under
// <idbDir>/today/<i>/<table>/ into memory and serves queries on them, for every persisted table, with
// the HDB's sym file as the enumeration domain. .idb.reload rereads the staging directory; after end of
// day it is empty, so the IDB serves empty tables until the next flush. Extension files load after the
// first reload and before the timer starts.
// @param -idbDir {string} the staging directory the writedown RDB flushes to
// @param -hdbDir {string} the HDB root, whose sym file enumerates the int-partitions
// @param [-schemaDir] {string} the schema directories; SCHEMA_DIR when absent
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env SCHEMA_DIR the schema directories, when -schemaDir is absent
// @capability idb serves queries on today's flushed rows, the int-partitions not yet merged into the
// HDB, and reloads them on .idb.reload
// @see .idb.reload
// @see components/intraday-writedown/README.md

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing IDB"];

// @desc Staging directory (hsym) — root of <idbDir>/today/<i>/<table>/
.idb.dir:` sv (hsym `$first CLI_ARGS[`idbDir]),`today;

// @desc HDB root path (string) — sym enumeration domain
.idb.hdb:first CLI_ARGS[`hdbDir];

// Schemas, so the tables exist (empty) before the first reload; only persisted tables are served
.main.loadDir["Schema"; $[`schemaDir in key CLI_ARGS; first CLI_ARGS[`schemaDir]; getenv`SCHEMA_DIR]];
.catalog.checkSchemas[tables`.];
![`.; (); 0b; tables[`.] except .catalog.persisted[]];
@[;`sym;`g#] each tables`.;
.idb.tables:{[] .catalog.persisted[] inter tables`.};

// Change directory to the HDB root and load the sym vector for enumeration resolution. On a fresh
// install the sym file does not exist yet — the first reload after the first flush loads it.
system "mkdir -p '",.idb.hdb,"'";
system"cd ",.idb.hdb;
@[{`sym set get`:sym};`;{.log.info["IDB: sym file not loaded yet (will load on first reload)"]}];

// @desc Read a splayed table off disk if its directory exists, else return an empty list
.idb.get:{$[count key x;select from get x;()]};

// @desc Refresh the sym domain, clear the tables, and reload every today/<i>/ int-partition
.idb.reload:{[]
    @[{`sym set get`:sym};`;{}];
    t:.idb.tables[];
    @[`.;t;0#];
    parts:asc key .idb.dir;
    if[not count parts;
        @[;`sym;`g#] each t;
        .log.info["IDB reload: empty (no int-partitions in staging)"];
        :`ok
        ];
    {[parts;tbl]
        d:raze .idb.get each {` sv .idb.dir,x,y,`}[;tbl] each parts;
        if[count d; tbl set @[d;`sym;`g#]]
        }[parts] each t;
    .log.info[("IDB reload: loaded %d int-partition(s)"; count parts)];
    `ok
    };

// Initial load in case the writedown RDB has already flushed before the IDB came up
.idb.reload[];

// @desc Evaluate incoming async messages — required for receiving `.idb.reload` signals
.z.ps:{value x};

// @desc Async query executor used by scatter-gather callers (see core/src/rdb.q)
.db.execAsync:{[reqID;src;query]
    res:@[value; query; {`error`msg!("Query failed";x)}];
    neg[.z.w] (`.qp.collectResult; reqID; src; res); neg[.z.w][];
 };

.timer.funcs[`gc]:{[] .Q.gc[]};

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

if[not system"t"; system"t 60000"];

.log.info[("IDB successfully initialized on port [%s] | staging=[%s]"; `long$first system"p"; string .idb.dir)];

.metrics.collectors[`idb]:{[]
    ts:.idb.tables[];
    raze (
        .metrics.g[`idb_int_partitions; "Int-partitions currently in the staging dir.";count @[key; .idb.dir; {()}]];
        $[0=count ts; 0#.metrics.i.schema;
            raze .metrics.gl[`idb_rows;"Rows loaded per table."]'[{enlist[`table]!enlist string x} each ts; count each value each ts]]
    )
 };
