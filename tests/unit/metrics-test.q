// tests/unit/metrics-test.q — core/utils/metrics.q: sample construction, what is handed to the prom
// module (prefix, const labels, escaping, null drop, gauges rebuilt per scrape, counters from running
// totals, failing collectors), the /metrics /health /ready routes and the idempotent .z.ph install.
// metrics.q reads CLI_ARGS and env at load and calls .log.warn: all stubbed here.
// The exposition needs the prom module (KxSystems/prometheus-kdb-exporter 2.x) on the module path; without
// it those assertions are skipped, and the 503 it answers then is tested instead.
// Run through: q tests/unit/run-unit.q -suite metrics -q
CLI_ARGS:(enlist `procName)!enlist enlist "UT_0";
WARNS:(); .log.warn:{[m] WARNS,:enlist m}; .log.info:{[m]}; .log.error:{[m] WARNS,:enlist m};
.timer.funcs:()!();
setenv[`METRICS_ENABLED; ""]; setenv[`METRICS_PREFIX; ""];
system"l ",.ut.home,"/core/utils/metrics.q";

// Is prom installed? Checked on disk, under the module search roots (.Q.m.SP), because a failing `use`
// prints every path it tried to the console.
PROM:any {[r] 0<count key hsym `$r,"/prom/init.q"} each .Q.m.SP;
NOPROM:"the prom module is not on the module path (QPATH or QHOME/mod)";
.t.true :{[name;f]   $[PROM; .ut.true[name;f];    .ut.skip[name;NOPROM]]};
.t.false:{[name;f]   $[PROM; .ut.false[name;f];   .ut.skip[name;NOPROM]]};
.t.match:{[name;f;e] $[PROM; .ut.match[name;f;e]; .ut.skip[name;NOPROM]]};

.ut.feature "load-time configuration";
.ut.false["METRICS_ENABLED unset -> disabled"; {.metrics.enabled}];
.ut.false["install is a no-op when disabled"; {.metrics.install[]}];
.ut.false["disabled -> prom is not loaded"; {.metrics.i.promOk}];
.ut.match["default prefix"; {.metrics.prefix}; "kdb_tick_"];
.ut.match["the const label proc comes from -procName"; {.metrics.constLabels}; (enlist `proc)!enlist "UT_0"];
.ut.match["the generic process collector is registered"; {key .metrics.collectors}; enlist `process];
.ut.true["readiness defaults to true"; {.metrics.ready[]}];
.ut.match["env parsing: METRICS_ENABLED=1 is parsed, not matched"; {setenv[`METRICS_ENABLED;enlist "1"]; r:1=.metrics.i.envJ[`METRICS_ENABLED;0]; setenv[`METRICS_ENABLED;""]; r}; 1b];
.ut.match["env parsing: unset -> default"; {.metrics.i.envJ[`NO_SUCH_VAR_UT; 7]}; 7];
.ut.false["prom never wraps .z.ps (the ingest path)"; {`ps in .metrics.i.handlers}];

.ut.feature "sample construction";
.ut.match["g: a one-row gauge without labels"; {.metrics.g[`x;"help";1]}; enlist `mname`mtype`mhelp`mlabels`mval!(`x;`gauge;"help";()!();1)];
.ut.match["gl: gauge with labels"; {first[.metrics.gl[`x;"h";(enlist `t)!enlist "a";2]]`mlabels}; (enlist `t)!enlist "a"];
.ut.match["c: counter"; {first[.metrics.c[`x;"h";3]]`mtype}; `counter];
.ut.match["cl: counter with labels"; {r:first .metrics.cl[`x;"h";(enlist `t)!enlist "a";3]; (r`mtype;r`mlabels)}; (`counter;(enlist `t)!enlist "a")];
.ut.eq["rows raze into one table"; {count raze (.metrics.g[`a;"";1];.metrics.g[`b;"";2])}; 2];
.ut.type["rows are tables"; {.metrics.g[`a;"";1]}; 98h];

.ut.feature "values, labels and text";
.ut.match["whole numbers and booleans are served as longs"; {.metrics.i.num each (1b;42i;42h;0x2a;42)}; 1 42 42 42 42];
.ut.match["reals and floats are served as floats"; {.metrics.i.num each (2.5e;1.5)}; 2.5 1.5];
.ut.match["label value escaping: backslash first, then quote and newline"; {.metrics.i.esc "a\\b\"c\nd"}; "a\\\\b\\\"c\\nd"];
.ut.match["symbol label value"; {.metrics.i.esc `sym}; "sym"];
.ut.match["one-char label value"; {.metrics.i.esc "P"}; enlist "P"];
.ut.match["help escaping leaves quotes alone"; {.metrics.i.escHelp "say \"hi\"\n"}; "say \"hi\"\\n"];
.ut.match["labels: const plus collector, the collector wins on a clash, as prom's symbols"; {.metrics.i.lbl (`proc`t)!("P";"x")}; `proc`t!`P`x];
.ut.match["labels: const only"; {.metrics.i.lbl ()!()}; (enlist `proc)!enlist `UT_0];
.ut.match["labels: a value is escaped before prom sees it"; {.metrics.i.lbl (enlist `t)!enlist "a\"b"}; `proc`t!(`UT_0;`$"a\\\"b")];
.ut.match["labels: none at all is prom's null symbol"; {c:.metrics.constLabels; .metrics.constLabels:()!(); r:.metrics.i.lbl ()!(); .metrics.constLabels:c; r}; `];
.ut.true["isnull: a null atom"; {.metrics.i.isnull 0N}];
.ut.false["isnull: a non-null atom"; {.metrics.i.isnull 1}];
.ut.false["isnull: a boolean is a value"; {.metrics.i.isnull 0b}];
.ut.true["isnull: a non-atom is malformed and dropped like a null"; {.metrics.i.isnull 1 2}];
.ut.true["isnull: a non-number is malformed"; {.metrics.i.isnull `x}];
.ut.true["isnull: an infinity is malformed"; {.metrics.i.isnull 0w}];
.ut.true["isnull: a real infinity too"; {.metrics.i.isnull -0we}];

.ut.feature "prom not loaded";
req:{[path] .metrics.i.ph (path; ()!())};
.ut.match["render is empty"; {.metrics.render[]}; ""];
.ut.true["/metrics -> 503 that names prom"; {.ut.like[req "metrics";"HTTP/1.1 503*prom module*"]}];
.ut.true["/health -> 200 still"; {.ut.like[req "health";"HTTP/1.1 200 OK*ok*"]}];

.ut.feature "loading prom";
if[PROM;
    .z.ph:{[x] .h.hn["200 OK";`txt;"before prom\n"]};
    PH0:.z.ph;
    .metrics.i.promOk:.metrics.i.loadProm[]];
.t.true["prom loads"; {.metrics.i.promOk}];
.t.true["prom's own .z.ph is not used: the previous one is put back"; {.z.ph~PH0}];
.t.true["prom wraps .z.pg for its request metrics"; {not .z.pg~value}];
.t.false["prom does not wrap .z.ps"; {`ps in key `.z}];
.t.false["request summaries are off unless PROM_REQUEST_SUMMARIES says otherwise"; {.prom.requestSummaries[]}];
.t.match["request buckets suit in-memory queries"; {.prom.requestBuckets[]}; .metrics.i.buckets];

.ut.feature ".metrics.render";
LINES:{"\n" vs .metrics.render[]};
.t.true["the process collector serves up, build_info and the timer"; {l:LINES[]; all (
    "kdb_tick_up{proc=\"UT_0\"} 1" in l;
    any l like "kdb_tick_build_info{proc=\"UT_0\",qversion=*} 1";
    "kdb_tick_timer_funcs{proc=\"UT_0\"} 0" in l;
    any l like "kdb_tick_start_time_seconds{proc=\"UT_0\"} *")}];
.t.true["process memory, symbols and handles are prom's, unprefixed and exact"; {l:LINES[]; all (
    all (last " " vs first l where l like "memory_heap_bytes *") in .Q.n; any l like "kdb_syms_total *"; any l like "kdb_handles_total *")}];
.t.false["metrics.q's own copies of them are gone"; {any LINES[] like "kdb_tick_q_*"}];
.metrics.collectors:()!();                       / deterministic output from here on
.metrics.collectors[`t1]:{[] raze (.metrics.g[`up;"Up.";1]; .metrics.gl[`rows;"Rows.";(enlist `table)!enlist "trade";10]; .metrics.gl[`rows;"Rows.";(enlist `table)!enlist "quote";20])};
out:$[PROM; .metrics.render[]; ""];
lines:"\n" vs out;
.t.true["HELP once per metric name, prefixed"; {1=sum lines like "# HELP kdb_tick_rows Rows."}];
.t.true["TYPE once per metric name"; {1=sum lines like "# TYPE kdb_tick_rows gauge"}];
.t.true["one sample per label set, const label first"; {all ("kdb_tick_rows{proc=\"UT_0\",table=\"trade\"} 10";"kdb_tick_rows{proc=\"UT_0\",table=\"quote\"} 20") in lines}];
.t.true["an unlabelled sample still carries the const label"; {"kdb_tick_up{proc=\"UT_0\"} 1" in lines}];
.t.true["samples of one name are grouped under its HELP/TYPE"; {i:lines?"# TYPE kdb_tick_rows gauge"; all lines[i+1 2] like "kdb_tick_rows{*"}];
.t.true["the exposition ends with a newline"; {"\n"=last out}];
.t.true["a custom prefix applies to what the collectors report"; {.metrics.prefix:"x_"; r:LINES[]; .metrics.prefix:"kdb_tick_"; ("x_up{proc=\"UT_0\"} 1" in r) and not any r like "kdb_tick_*"}];
.t.false["a gauge of the old prefix is gone on the next scrape"; {any LINES[] like "x_up*"}];
.metrics.collectors[`t2]:{[] .metrics.g[`gone;"Null sample.";0N]};
.t.false["a null sample is dropped, not served as 0"; {any LINES[] like "*gone*"}];
.metrics.collectors[`t3]:{[] .metrics.gl[`esc;"Escaped.";(enlist `t)!enlist "a\"b";1]};
.t.true["a label value is escaped in the exposition"; {"kdb_tick_esc{proc=\"UT_0\",t=\"a\\\"b\"} 1" in LINES[]}];
PEERS:("A";"B");
.metrics.collectors[`t4]:{[] raze .metrics.gl[`peer_alive;"Alive."]'[{(enlist `peer)!enlist x} each PEERS; count[PEERS]#1b]};
.t.true["a gauge serves every series reported"; {2=sum LINES[] like "kdb_tick_peer_alive{*"}];
.t.true["a series the collector stops reporting is gone from the next scrape"; {PEERS::enlist "A"; l:LINES[]; (1=sum l like "kdb_tick_peer_alive{*") and not any l like "*peer=\"B\"*"}];
.metrics.collectors[`t5]:{[] raze (.metrics.g[`mixed;"Mixed.";1]; .metrics.gl[`mixed;"Mixed.";(enlist `t)!enlist "x";2])};
.t.true["a name reported with two sets of label keys is skipped and logged; the rest still serve"; {n:count WARNS; l:LINES[];
    (count[WARNS]>n) and (any WARNS like "metrics: mixed not published:*") and "kdb_tick_up{proc=\"UT_0\"} 1" in l}];
.metrics.collectors _: `t5;

.ut.feature "counters from running totals";
TOTAL:5;
.metrics.collectors[`c1]:{[] raze (.metrics.c[`msgs_total;"Messages.";TOTAL]; .metrics.cl[`bad_total;"Bad.";(enlist `sub)!enlist "s";0])};
cval:{[nm] l:LINES[]; "J"$last " " vs first l where l like nm,"{*"};
.t.match["the first scrape serves the running total"; {cval "kdb_tick_msgs_total"}; 5];
.t.true["TYPE is counter"; {"# TYPE kdb_tick_msgs_total counter" in LINES[]}];
.t.match["a total still at zero is served as 0, not missing"; {cval "kdb_tick_bad_total"}; 0];
.t.match["the counter adds the change since the last scrape"; {TOTAL::12; cval "kdb_tick_msgs_total"}; 12];
.t.match["no change, no increment"; {cval "kdb_tick_msgs_total"}; 12];
.t.match["a total that falls (a reset) adds the new total: the counter never goes down"; {TOTAL::3; cval "kdb_tick_msgs_total"}; 15];
.t.match["and then counts on from there"; {TOTAL::4; cval "kdb_tick_msgs_total"}; 16];
.t.match["a null total is not served and leaves the counter where it was"; {TOTAL::0N; r:cval "kdb_tick_msgs_total"; TOTAL::4; r}; 16];
.metrics.collectors _: `c1;

.ut.feature "failing collectors";
.metrics.collectors[`bad]:{[] '"collector exploded"};
.t.true["a failing collector is skipped; the others still serve"; {n:count WARNS; r:LINES[]; (count[WARNS]>n) and "kdb_tick_up{proc=\"UT_0\"} 1" in r}];
.t.true["the warning names the failure"; {any WARNS like "metrics: collector failed: collector exploded"}];
.metrics.collectors[`notatable]:{[] 42};
.t.true["a collector returning a non-table is ignored"; {"kdb_tick_up{proc=\"UT_0\"} 1" in LINES[]}];
.t.true["no collectors -> prom's own metrics, none of ours"; {c:.metrics.collectors; .metrics.collectors:()!(); r:LINES[]; .metrics.collectors:c; (any r like "memory_heap_bytes *") and not any r like "kdb_tick_up*"}];
.t.true["only null samples -> none of our gauges"; {c:.metrics.collectors; .metrics.collectors:(enlist `n)!enlist {[] .metrics.g[`z;"";0N]}; r:LINES[]; .metrics.collectors:c; not any raze r like/: ("kdb_tick_z*";"kdb_tick_up*")}];
.t.true["a counter stays for the process's life, as prom keeps it"; {c:.metrics.collectors; .metrics.collectors:()!(); r:LINES[]; .metrics.collectors:c; any r like "kdb_tick_msgs_total{*"}];

.ut.feature ".metrics.i.ph routes";
.t.true["/metrics -> 200 text with the exposition"; {.ut.like[req "metrics";"HTTP/1.1 200 OK*kdb_tick_up*"]}];
.t.true["/metrics?verbose=1 -> the query string is ignored"; {.ut.like[req "metrics?verbose=1";"HTTP/1.1 200 OK*kdb_tick_up*"]}];
.t.true["/metrics -> 500 and a warning when serving fails"; {r0:.metrics.render; .metrics.render:{[] '"boom"}; n:count WARNS; r:req "metrics"; .metrics.render:r0; (.ut.like[r;"HTTP/1.1 500*"]) and count[WARNS]>n}];
.ut.true["/health -> 200 ok"; {.ut.like[req "health";"HTTP/1.1 200 OK*ok*"]}];
.ut.true["/ready -> 200 when .metrics.ready is 1b"; {.ut.like[req "ready";"HTTP/1.1 200 OK*ready*"]}];
.ut.true["/ready -> 503 when .metrics.ready is 0b"; {.metrics.ready:{[] 0b}; r:req "ready"; .metrics.ready:{[] 1b}; .ut.like[r;"HTTP/1.1 503*not ready*"]}];
.ut.true["/ready -> 503 when .metrics.ready returns a non-boolean"; {.metrics.ready:{[] 1}; r:req "ready"; .metrics.ready:{[] 1b}; .ut.like[r;"HTTP/1.1 503*"]}];
.ut.true["/ready -> 503 and a warning when .metrics.ready signals"; {.metrics.ready:{[] '"nope"}; n:count WARNS; r:req "ready"; .metrics.ready:{[] 1b}; (.ut.like[r;"HTTP/1.1 503*"]) and count[WARNS]>n}];
.ut.true["an unknown route falls through to the previous owner (404 default)"; {.ut.like[req "other";"HTTP/1.1 404*"]}];
.ut.true["the root route falls through too"; {.ut.like[req "";"HTTP/1.1 404*"]}];
.ut.true["a bare string request (no header dict) is accepted"; {.ut.like[.metrics.i.ph "health";"HTTP/1.1 200 OK*"]}];

.ut.feature ".metrics.install";
.metrics.enabled:1b;
.z.ph:{[x] .h.hn["200 OK";`txt;"owner\n"]};
.ut.true["install returns 1b when enabled"; {.metrics.install[]}];
.ut.true[".z.ph is the metrics handler"; {.z.ph~.metrics.i.ph}];
.ut.true["the previous owner answers unknown routes"; {.ut.like[.z.ph ("whatever";()!());"HTTP/1.1 200 OK*owner*"]}];
.ut.true["metrics routes are answered first"; {.ut.like[.z.ph ("health";()!());"HTTP/1.1 200 OK*ok*"]}];
.ut.true["a re-install keeps the original previous owner (no self-capture)"; {.metrics.install[]; .metrics.install[]; .ut.like[.z.ph ("whatever";()!());"HTTP/1.1 200 OK*owner*"]}];
