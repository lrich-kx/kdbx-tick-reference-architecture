// A predicate in a conditional argument: refused, .res.when takes a setting name.
.comp.name:`$"lambda-arg"; .comp.core:"2.0.0";
.comp.roles:flip `name`script`port`args!flip enlist
  (`PROBE; "core/src/hdb.q"; "5902"; ("-x";"1";.res.when[{[i;s] 1b};("-probe";"1")]));
