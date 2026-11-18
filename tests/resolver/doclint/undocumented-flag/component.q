// A role whose script's qdoc doclint checks: tests/resolver/catalog.sh, case undocumented-flag.
.comp.name:`$"lint-undocumented-flag"; .comp.core:"2.0.0";
.comp.defaults:(enlist `WIDGET_PORT)!enlist "5091";
.comp.roles:flip `name`script`port`args`provides!flip enlist
  (`WIDGET; .comp.dir,"/widget.q"; `WIDGET_PORT; ("-widgetDir";"/tmp/w";"-colour";"red"); enlist `widget);
