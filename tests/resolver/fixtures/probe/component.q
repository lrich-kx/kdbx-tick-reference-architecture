/ component.q
.comp.name:`probe; .comp.core:"1.0.0";
.comp.defaults:`PROBE_PORT`PROBE_INTERVAL!("5040";"5000");
.comp.roles:flip `name`script`port`args!flip enlist
  (`PROBE; .comp.dir,"/probe.q"; `PROBE_PORT; ("-interval";"$PROBE_INTERVAL"));
.comp.needs:flip `role`arg`provides!flip enlist
  (`PROBE; "-gwPort"; `gateway);
.comp.extend:flip `role`load!flip enlist
  (`GW; enlist .comp.dir,"/probe-gw.q");
