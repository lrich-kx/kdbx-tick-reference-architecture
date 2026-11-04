// kx-auth-envoy fixture: the kx-auth Envoy-gateway demo as an out-of-repo component. Its contract matches the
// real add-on's (kx-auth public/demos/envoy-gateway/roles.q); only the two .q files are stubs.
//   - an extension on the gateway provider (auth wrapper file, its env, GW made internal)
//   - ENVOY: a non-q `command` role, fronting the GW; it needs the GW and the IdP via env
//   - KEYCLOAK: an `external` IdP, only an address
//
// Two stages on the GW: auth-early.q (stage `early) loads the modules before core/src/gw.q loads the
// analytics, which kx.auth's protect wraps at definition; auth-ext.q (stage `process) activates after gw.q,
// at .ra.extend[], because gw.q sets .z.pc without composing.
//
// NB the ext file path is absolute (out-of-repo): .res.dir, the directory this roles.q was loaded from.
d:.res.dir;                                 // this component's own directory

.res.ext `select`files`stage!(
  (enlist `provides)!enlist `gateway;
  enlist d,"/auth-early.q";
  `early);

// --nocompile is aimeta's: the real auth-ext.q compiles the GW's -analyticsDir itself, because aimeta's init[]
// would compile the GW script's own directory (core/src), not the add-on's analytics.
.res.ext `select`files`args`env`set!(
  (enlist `provides)!enlist `gateway;
  enlist d,"/auth-ext.q";
  enlist "--nocompile";
  `DEMO_USERPASS`HEALTHCHECK_CREDS_FILE!("$DEMO_USERPASS";"$HEALTHCHECK_CREDS_FILE");
  `expose`files!(`internal;
    ("module:kx.auth";"module:kx.rbac";"file:$DEMO_USERPASS";"file:$HEALTHCHECK_CREDS_FILE")));

// The proxy is only a boundary if it is the SOLE path in. With query-scaling attached, REST is served by
// the REST adapters, not the GW, so every REST front door is closed too, and Envoy fronts whichever
// exists (its optional need below). Found by the resolver: before this, REST_GW_0 stayed public.
.res.ext `select`set!(
  (enlist `provides)!enlist `$"rest-adapter";
  (enlist `expose)!enlist `internal);

.res.role `name`kind`command`port`expose`image`needs`after!(
  `ENVOY; `command; ("envoy";"-c";"/etc/envoy/envoy.yaml";"--log-level";"$ENVOY_LOG_LEVEL");
  `ENVOY_PORT; `public; "$ENVOY_IMAGE";
  (`provides`env`wait!(`gateway;`KX_GATEWAY_ADDR;1b);
   `provides`env`many`required`wait!(`$"rest-adapter";`KX_REST_ADDR;1b;0b;1b);
   `provides`env`wait!(`idp;`KX_IDP_ADDR;0b));
  ());

.res.role `name`kind`provides`port`host!(
  `KEYCLOAK; `external; enlist `idp; `KEYCLOAK_PORT; `KEYCLOAK_HOST);
