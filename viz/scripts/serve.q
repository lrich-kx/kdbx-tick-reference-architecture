// viz/scripts/serve.q — the Stack Visualizer's web server, started by viz/viz.sh (do not run it by hand).
//
//   VIZ_DIST       the built app, served at /
//   VIZ_OUT        the output directory, its stacks/ served at /stacks/
//   VIZ_COMPONENTS the components now resolved (comma list), VIZ_AVAILABLE every attachable one, VIZ_EXTRA the -x dirs
//   VIZ_SH         viz.sh, which re-resolves `local` for /api/resolve
//   VIZ_LIVE_PORT, VIZ_LIVE_TOKEN, VIZ_LIVE_RUNNER  set by viz.sh --live: where the page finds the live bridge
//                  (bridge.q) and the token it presents there; /api/info.json then carries them as `live`, and
//                  /api/resolve is refused (the page shows the stack that runs)
//
// GET only, and only to a request whose Host is this machine's loopback (no page elsewhere can reach it through
// a rebound name). Serves files under those two roots and the two /api routes; no listings, no `..` (a symlink
// under a root is followed: both roots are written by viz.sh and the build). Writes nothing itself (viz.sh --resolve writes under VIZ_OUT). Answers no q IPC call.

.viz.env:{$[count r:getenv x;r;""]};
.viz.dist:.viz.env`VIZ_DIST; .viz.out:.viz.env`VIZ_OUT;
.viz.list:{x where 0<count each x} "," vs;     // a comma list, empty items dropped
.viz.comps:.viz.list .viz.env`VIZ_COMPONENTS;
.viz.avail:.viz.list .viz.env`VIZ_AVAILABLE;
.viz.xnames:.viz.list .viz.env`VIZ_EXTRA_NAMES;
.viz.extra:.viz.list .viz.env`VIZ_EXTRA;

.viz.types:(".html";".js";".mjs";".css";".json";".svg";".txt";".woff2";".woff";".png";".ico";".map";".md")!
  ("text/html; charset=utf-8";"text/javascript; charset=utf-8";"text/javascript; charset=utf-8";"text/css; charset=utf-8";
   "application/json; charset=utf-8";"image/svg+xml";"text/plain; charset=utf-8";"font/woff2";"font/woff";"image/png";
   "image/x-icon";"application/json; charset=utf-8";"text/markdown; charset=utf-8");

.viz.reply:{[code;ct;body]   // body: a char vector (bytes as chars)
  "HTTP/1.1 ",code,"\r\nContent-Type: ",ct,"\r\nContent-Length: ",(string count body),"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",body};
.viz.text:{[code;m] .viz.reply[code;"text/plain; charset=utf-8";m]};
.viz.jstr:{"\"",(ssr/[x;("\\";"\"";"\n";"\r";"\t");("\\\\";"\\\"";"\\n";"\\r";"\\t")]),"\""};
.viz.jlist:{"[",(","sv .viz.jstr each x),"]"};

// percent-decoding, so %2e%2e is seen as ..
.viz.unhex:{[s] r:""; i:0;
  while[i<count s;
    $[("%"=s i)&(i+2)<count s;[r,:"c"$16 sv "0123456789abcdef"?lower s i+1 2; i+:3];[r,:s i; i+:1]]];
  r};

// the file for a url path under root, or "" (not found, a directory, a `..` segment, a NUL or backslash)
.viz.file:{[root;p]
  p:.viz.unhex p;
  if[(0=count p)|"/"<>first p;:""];
  if[any p in "\\",`char$0;:""];
  if[any ("..";".") in\: "/" vs p;:""];
  f:root,p; if[(last p)="/";f:f,"index.html"];
  $[-11h=type @[key;hsym`$f;`];f;""]};

.viz.serve:{[root;p]
  f:.viz.file[root;p];
  if[0=count f;:.viz.text["404 Not Found";"not found\n"]];
  ext:$[count i:where "."=f;(last i)_f;""]; ct:$[ext in key .viz.types;.viz.types ext;"application/octet-stream"];
  .viz.reply["200 OK";ct;"c"$read1 hsym`$f]};

.viz.query:{[q] d:(`$())!(); if[0=count q;:d]; kv:"=" vs/: "&" vs q; (`$.viz.unhex each first each kv)!{.viz.unhex $[1<count x;"="sv 1_x;""]} each kv};

.viz.live:(0<count .viz.env`VIZ_LIVE_TOKEN)&(0<count .viz.env`VIZ_LIVE_PORT)&all (.viz.env`VIZ_LIVE_PORT) in .Q.n;
.viz.liveInfo:{$[.viz.live;",\"live\":{\"port\":",(.viz.env`VIZ_LIVE_PORT),",\"token\":",.viz.jstr[.viz.env`VIZ_LIVE_TOKEN],",\"runner\":",.viz.jstr[.viz.env`VIZ_LIVE_RUNNER],"}";""]};
.viz.info:{"{\"components\":",.viz.jlist[.viz.comps],",\"available\":",.viz.jlist[.viz.avail],",\"extra\":",.viz.jlist[.viz.extra],.viz.liveInfo[],"}"};

.viz.okname:{all x in .Q.an,"-_"};

// re-resolve `local` with the components named; viz.sh --resolve writes OUT/stacks/local/ (stack.json, or refused.txt)
.viz.resolve:{[cs]
  if[.viz.live;:.viz.text["409 Conflict";"live mode shows the stack that runs; restart viz.sh without --live to compose\n"]];
  names:.viz.list cs;
  if[not all .viz.okname each names;:.viz.text["400 Bad Request";"bad component name\n"]];
  if[count bad:names where not names in .viz.avail;
    :.viz.text["400 Bad Request";"not an attachable component: ",(", " sv bad),"\n"]];
  names:distinct names except .viz.xnames;   // an -x add-on is attached by -x, not named in -components
  system "\"",.viz.env[`VIZ_SH],"\" --resolve \"",(","sv names),"\" > /dev/null 2>&1; true";
  .viz.comps::names;
  rf:.viz.out,"/stacks/local/refused.txt";
  $[count key hsym`$rf;.viz.text["409 Conflict";"c"$read1 hsym`$rf];
    .viz.reply["200 OK";"application/json; charset=utf-8";"{\"ok\":true}"]]};

// a Host header naming the loopback: 127.0.0.1, localhost or [::1], with or without a port
.viz.local:{[hd] h:$[`Host in key hd;hd`Host;`host in key hd;hd`host;""]; h:$[h like "[[]*";(1+h?"]")#h;(h?":")#h];
  h in ("127.0.0.1";"localhost";"[::1]")};

.z.ph:{[x]
  if[not .viz.local x 1;:.viz.text["403 Forbidden";"loopback Host only\n"]];
  u:"/",first x; i:first u?"?"; path:i#u; q:(i+1)_u;
  r:.[{[path;q]
    if[path~"/api/info.json";:.viz.reply["200 OK";"application/json; charset=utf-8";.viz.info[]]];
    if[path~"/api/resolve";c:.viz.query[q];
      :$[`components in key c;.viz.resolve c`components;.viz.text["400 Bad Request";"components= required\n"]]];
    if[path like "/api/*";:.viz.text["404 Not Found";"not found\n"]];
    if[path like "/stacks/*";:.viz.serve[.viz.out,"/stacks";(count "/stacks")_ path]];
    .viz.serve[.viz.dist;path]};(path;q);{[e] .viz.text["500 Internal Server Error";e,"\n"]}];
  r};
// .z.ph's string is sent as the whole response when it starts with HTTP/
.z.pp:{[x] .viz.text["405 Method Not Allowed";"GET only\n"]};
.z.pg:.z.ps:.z.pi:.z.ws:{'"no q IPC"};
