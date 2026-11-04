// tests/resolver/compare.q — golden (Nick's launcher) vs resolver output, per FORMAT.md section 5.
// Usage: q tests/resolver/compare.q -stack <s> [-golden <file>] [-actual <file>]    exit 0 = identical, 1 = differences
a:.Q.opt .z.x;
st:first a`stack;
home:getenv`RA_HOME; if[not 10h=type home;home:""];
gf:$[`golden in key a;first a`golden;"tests/resolver/golden/",st,".tsv"];
af:$[`actual in key a;first a`actual;"tests/resolver/out/",st,"/stack.tsv"];
US:"c"$31;
if[()~key hsym `$gf;-2 "compare: missing golden ",gf;exit 1];
if[()~key hsym `$af;-2 "compare: missing resolver output ",af;exit 1];

// strip RA_HOME prefixes (absolute or literal $RA_HOME) so absolute and repo-relative paths compare equal
nrm:{[s] s:ssr[s;"$RA_HOME/";""]; $[count home;ssr[s;home,"/";""];s]};
rd:{[f] l:read0 hsym `$f; l where 0<count each l};
flag:{[t] (2<=count t)&("-"=first t)&(t 1) in .Q.a,.Q.A};
prs:{[toks]
  toks:nrm each toks;
  r:()!(); cur:`$"";
  i:0;
  while[i<count toks;
    t:toks i; i+:1;
    if[flag t;cur:`$t; if[not cur in key r;r[cur]:enlist ()]; ];
    if[not flag t;if[not null cur;r[cur]:r[cur],enlist t]]];
  r};
envd:{[s] if[0=count s;:(`$())!()]; kv:{p:x?"=";(`$p#x;nrm (p+1)_x)} each US vs s; (first each kv)!last each kv};
golden:{[] ls:rd gf; r:()!(); k:0;
  while[k<count ls; p:"\t" vs ls k; k+:1; r[`$p 0]:(envd p 1;US vs p 2)]; r};
actual:{[] ls:rd af; r:()!(); k:0;
  while[k<count ls; p:"\t" vs ls k; k+:1;
    if[(p[3]~"service")&not p[4]~"external"; r[`$p 0]:(envd p 5;US vs p 6)]]; r};
g:golden[]; ac:actual[];
errs:0;
bad:{[m] -1 m; errs+:1};
miss:(key g) except key ac; extra:(key ac) except key g;
{-1 "  only in golden (Nick's launcher): ",string x} each miss;
{-1 "  only in resolver: ",string x} each extra;
errs+:count miss; errs+:count extra;
both:(key g) inter key ac;
k:0;
while[k<count both;
  n:both k; k+:1; ge:(g n) 0; ae:(ac n) 0; gc:(g n) 1; acm:(ac n) 1;
  msgs:();
  ek:(key ge) union key ae;
  e:0; while[e<count ek;
    x:ek e; e+:1;
    gv:$[x in key ge;ge x;"<absent>"]; av:$[x in key ae;ae x;"<absent>"];
    if[not gv~av;msgs,:enlist "  ENV ",string[x],": golden=",gv," resolver=",av]];
  if[not (nrm gc 1)~nrm acm 1;msgs,:enlist "  script: golden=",(nrm gc 1)," resolver=",nrm acm 1];
  gp:prs 2_gc; ap:prs 2_acm;
  fk:(key gp) union key ap;
  e:0; while[e<count fk;
    x:fk e; e+:1;
    gv:$[x in key gp;gp x;enlist "<absent>"]; av:$[x in key ap;ap x;enlist "<absent>"];
    if[not gv~av;msgs,:enlist "  ARG ",string[x],": golden=",(" " sv gv)," resolver=",(" " sv av)]];
  if[count msgs;-1 (string n),": DIFF";{-1 x} each msgs;errs+:1]];
-1 "compare ",st,": ",string[count both]," common instances, ",$[errs;string[errs]," difference(s)";"identical"];
exit `int$errs>0
