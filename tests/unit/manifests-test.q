// tests/unit/manifests-test.q — every components/<name>/component.q manifest, checked from q.
// A manifest is q: the resolver (core/scripts/resolve.q, .res.loadc) loads it with \l, with .comp.dir set
// to the component's directory and .res.when defined, and reads the .comp.* it leaves behind. This suite
// loads each one the same way and pins the contract (ADDONS.md): the name/directory agreement, semver
// version and core strings with a core major that matches core/VERSION, requires naming real components,
// kx.* module names, roles / extend tables whose script and load files exist, and extension rows naming
// roles some manifest declares. tests/test_components.py and the resolver check the rest.
// Run through: q tests/unit/run-unit.q -suite manifests -q
compDir:.ut.home,"/components";
names:string (key hsym `$compDir) except `README.md;
names:names where {not ()~key hsym `$x} each (compDir,"/"),/:names,\:"/component.q";
coreVersion:trim first read0 hsym `$.ut.home,"/core/VERSION";
coreMajor:first "." vs coreVersion;
isSemver:{[v] $[not 10h=type v; 0b; not 3=count p:"." vs v; 0b; all (0<count each p) and all each p in\: "0123456789"]};
exists:{[f] not ()~key hsym `$.ut.home,"/",f};
// What the resolver defines before it loads a manifest: .res.when (a conditional argument) and the two
// helpers it calls, taken from resolve.q itself.
.ut.loadDefs["core/scripts/resolve.q"; `.res.s`.res.strs`.res.when];
// Load one manifest as .res.loadc does (the .comp.* reset first, then \l) and return what it set
loadm:{[f;dir]
    .comp.name:`; .comp.core:.comp.version:""; .comp.requires:.comp.modules:`symbol$();
    .comp.catalog:.comp.schemas:.comp.common:(); .comp.roles:.comp.extend:();
    .comp.defaults:(enlist `)!enlist (::); .comp.serviceDefaults:(`symbol$())!();
    .comp.dir:dir;
    system "l ",f;
    `name`requires`version`core`modules`defaults`roles`extend`catalog!(.comp.name; (),.comp.requires; .comp.version;
      .comp.core; (),.comp.modules; (key[.comp.defaults] except `)#.comp.defaults; .comp.roles; .comp.extend; .comp.catalog)
 };
manifest:{[n] loadm[compDir,"/",n,"/component.q"; "$RA_HOME/components/",n]};
CORE:loadm[.ut.home,"/core/component.q"; "$RA_HOME/core"];
// role names a table row names: a symbol or symbol list; a "$SETTING" string names roles only at resolve time
roleSyms:{[r] $[10h=type r; `symbol$(); (),r]};
fileCells:{[t;c] $[not 98h=type t; (); c in cols t; raze {$[10h=type x; enlist x; x]} each t c; ()]};

.ut.feature "discovery";
.ut.true["the template and every real component have a manifest"; {all ("_template";"query-api";"dual-mode";"mcp";"deploy") in names}];
.ut.eq["ten manifests"; {count names}; 10];
.ut.true["core/component.q loads and declares the six core roles"; {all `TP`RDB`HDB`FH`RTE`GW in CORE[`roles]`name}];

MF:();
check:{[n]
    .ut.feature "components/",n,"/component.q";
    N::n;
    .ut.true["the manifest loads as q (with .comp.dir and .res.when set, as the resolver does)"; {M::manifest N; 99h=type M}];
    MF,::enlist M;
    .ut.type["name is a symbol atom"; {M`name}; -11h];
    $[n~"_template";
        .ut.match["the template's name is `template"; {M`name}; `template];
        .ut.match["name is the directory name"; {M`name}; `$n]];
    .ut.true["version is a semver string"; {isSemver M`version}];
    .ut.true["core is a semver string"; {isSemver M`core}];
    .ut.match["core major matches core/VERSION"; {first "." vs M`core}; coreMajor];
    .ut.type["requires is a symbol list"; {M`requires}; 11h];
    .ut.true["requires name real components"; {all M[`requires] in `$names}];
    .ut.false["a component does not require itself"; {M[`name] in M`requires}];
    .ut.type["modules is a symbol list"; {M`modules}; 11h];
    .ut.true["modules are kx.* names"; {all {x like "kx.*"} each string M`modules}];
    .ut.true["roles, when present, is a table"; {(()~M`roles) or 98h=type M`roles}];
    .ut.true["extend, when present, is a table"; {(()~M`extend) or 98h=type M`extend}];
    .ut.match["every role script exists in the repo"; {f:fileCells[M`roles;`script]; f where not exists each f}; ()];
    .ut.match["every extension load file exists in the repo"; {f:fileCells[M`extend;`load]; f where not exists each f}; ()];
    .ut.match["every catalog file exists in the repo"; {f:{$[10h=type x; enlist x; x]} M`catalog; f where not exists each f}; ()];
 };
check each names;

.ut.feature "cross-component";
// Every role an extension row names is declared somewhere: core, a component (its own roles included). The one
// exception is documented in ADDONS.md ("Rules beyond the column tables"): dual-mode's BATCH row extends a role no
// manifest declares, which is not an error. Pinning the exact exceptions keeps a misspelt role from passing.
declared:distinct CORE[`roles][`name],raze {$[98h=type x`roles; x[`roles]`name; `symbol$()]} each MF;
.ut.match["every role an extension names is declared by core or some component (BATCH, by ADDONS.md, aside)"; {
    r:distinct raze {$[98h=type x`extend; raze roleSyms each x[`extend]`role; `symbol$()]} each MF;
    r except declared}; enlist `BATCH];
.ut.true["the role check sees the extension rows (not vacuous)"; {20<sum {$[98h=type x`extend; count x`extend; 0]} each MF}];
.ut.true["role names are unique across components, except declared replacements"; {
    n:raze {t:x`roles; $[98h=type t; t[`name] where not $[`replace in cols t; t`replace; count[t]#0b]; `symbol$()]} each MF;
    (count n)=count distinct n}];
.ut.true["names are unique"; {n:{x`name} each MF; count[n]=count distinct n}];
.ut.true["the dependency graph is acyclic (requires resolves in finite steps)"; {
    g:(`$names)!{x`requires} each MF;
    walk:{[g;seen;n] if[n in seen; '"cycle at ",string n]; raze (enlist n),.z.s[g;seen,n] each g n};
    .[{[g;walk] walk[g;`symbol$()] each key g; 1b}; (g;walk); {0b}]}];
.ut.true["a cycle would be detected (self-check of the walk)"; {
    g:`a`b!(enlist `b;enlist `a);
    walk:{[g;seen;n] if[n in seen; '"cycle at ",string n]; raze (enlist n),.z.s[g;seen,n] each g n};
    `cycle~.[{[g;walk] walk[g;`symbol$()] each key g; 1b}; (g;walk); {`cycle}]}];
mf:{[n] MF names?n};                            / manifest by directory name (string)
.ut.true["mcp is q-free: no roles, no extensions, requires query-api"; {m:mf "mcp"; (()~m`roles) and (()~m`extend) and (m`requires)~enlist `$"query-api"}];
.ut.true["deploy is a packaging layer: no roles, no extensions, no settings"; {m:mf "deploy"; (()~m`roles) and (()~m`extend) and 0=count m`defaults}];
.ut.true["requires form a tree rooted at core: query-api, batch-ingest, intraday-writedown and query-scaling need nothing"; {all 0=count each {(mf x)`requires} each ("query-api";"batch-ingest";"intraday-writedown";"query-scaling")}];

.ut.feature "a manifest is q";
// The old manifests were sed-read data that \l could not load (a bare `batch-ingest parses as a subtraction).
// Now the resolver \l's them, so a hyphenated name is quoted and the file loads.
.ut.true["every hyphenated component writes its name quoted (`$\"name\")"; {
    h:names where "-" in/: names;
    all {[n] any (read0 hsym `$compDir,"/",n,"/component.q") like ".comp.name:`$\"",n,"\";*"} each h}];
.ut.match["\\l on batch-ingest's manifest loads and names it"; {loadm[compDir,"/batch-ingest/component.q"; "$RA_HOME/components/batch-ingest"]`name}; `$"batch-ingest"];
.ut.true["the template says the resolver loads the file as q"; {ls:read0 hsym `$compDir,"/_template/component.q"; any ls like "*loads the file as q*"}];
.ut.false["...and no longer says it is not loadable"; {ls:read0 hsym `$compDir,"/_template/component.q"; any ls like "*not loadable q*"}];
