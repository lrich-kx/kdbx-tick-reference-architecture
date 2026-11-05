// A role whose script's qdoc doclint checks: tests/resolver/catalog.sh, case good.
.comp.name:`$"lint-good"; .comp.core:"1.0.0";
.comp.defaults:(enlist `WIDGET_PORT)!enlist "5091";
.comp.roles:flip `name`script`port`args`provides!flip enlist
  (`WIDGET; .comp.dir,"/widget.q"; `WIDGET_PORT; ("-widgetDir";"/tmp/w"); enlist `widget);
.comp.needs:flip `role`arg`provides!flip enlist (`WIDGET; "-tpPort"; `tickerplant);
// An extension of the role, whose file documents the flag its row passes
.comp.extend:flip `role`load`args!flip enlist (`WIDGET; enlist .comp.dir,"/widget-ext.q"; ("-colour";"red"));
