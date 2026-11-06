// A role whose script's qdoc doclint checks: tests/resolver/catalog.sh, case env-unnamed.
.comp.name:`$"lint-env-unnamed"; .comp.core:"1.0.0";
.comp.defaults:`WIDGET_PORT`WIDGET_COLOUR!("5091";"blue");
.comp.roles:flip `name`script`port`args`provides!flip enlist
  (`WIDGET; .comp.dir,"/widget.q"; `WIDGET_PORT; ("-widgetDir";"/tmp/w"); enlist `widget);
