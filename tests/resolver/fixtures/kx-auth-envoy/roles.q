// kx-auth-envoy fixture: the kx-auth Envoy-gateway demo as an out-of-repo component. Its contract matches the
// real add-on's (kx-auth public/demos/envoy-gateway/roles.q); only the two .q files are stubs.
//   - two extensions on the gateway provider: the modules at stage `early (before the GW defines analytics
//     that kx.auth wraps at definition), then activation at stage `process (at .ra.extend[], after the GW
//     has set its handlers); with the mounts, uid and healthcheck the GW needs
//   - `internal on every rest-adapter: the proxy is a boundary only if it is the sole way in
//   - ENVOY and KEYCLOAK: `command roles (any program, in its own image), Envoy the only public instance
//
// .res.dir is this directory while the file loads, so every path below is absolute.
d:.res.dir;

.res.ext `select`files`stage!(
  (enlist `provides)!enlist `gateway;
  enlist d,"/auth-early.q";
  `early);

// --nocompile is aimeta's: the real auth-ext.q compiles the GW's -analyticsDir itself, because aimeta's init[]
// would compile the GW script's own directory (core/src), not the add-on's analytics.
// expose `loopback: the demo's CLI checks assert identity over raw qIPC from the host; a deployment says `internal.
.res.ext `select`files`args`env`set!(
  (enlist `provides)!enlist `gateway;
  enlist d,"/auth-ext.q";
  enlist "--nocompile";
  `DEMO_USERPASS`HEALTHCHECK_CREDS_FILE`PROCESS_LOG_DIR`QPATH`LD_LIBRARY_PATH!(
    "$DEMO_USERPASS";"$HEALTHCHECK_CREDS_FILE";"/tmp/proclogs";"/opt/conda/mod:/opt/kx/mod";"/opt/conda/lib");
  `expose`user`ready`files!(
    `loopback;
    "$DEMO_RUN_UID:$DEMO_RUN_GID";
    (`cmd;"q $KX_AUTH_ENVOY_DIR/q-scripts/healthcheck.q -q");
    ("$KX_AUTH_MODULES/auth=/opt/kx/mod/kx/auth";
     "$KX_AUTH_MODULES/rbac=/opt/kx/mod/kx/rbac";
     "$KX_AIMETA_DIR=/opt/kx/mod/kx/aimeta";
     "$KX_AX_DIR=/opt/kx/mod/kx/ax";
     "$KX_AUTH_ENVOY_DIR/.pixi/envs/default/lib/q/mod=/opt/conda/mod";
     "$KX_AUTH_ENVOY_DIR/.pixi/envs/default/lib/libpcre2-8.so.0=/opt/conda/lib/libpcre2-8.so.0";
     "$KX_AUTH_ENVOY_DIR/q-scripts:rw")));

.res.ext `select`set!(
  (enlist `provides)!enlist `$"rest-adapter";
  (enlist `expose)!enlist `internal);

.res.role `name`kind`command`port`expose`image`files`extraPorts`needs`after!(
  `ENVOY; `command; ("envoy";"-c";"/etc/envoy/envoy.yaml";"--log-level";"$ENVOY_LOG_LEVEL");
  `ENVOY_PORT; `public; "$ENVOY_IMAGE";
  ("$KX_AUTH_ENVOY_DIR/envoy/envoy.yaml=/etc/envoy/envoy.yaml";
   "$KX_AUTH_ENVOY_DIR/envoy/principal.lua=/etc/envoy/principal.lua");
  ("10001";"10002";"9901");
  (`provides`env`wait!(`gateway;`KX_GATEWAY_ADDR;1b);
   `provides`env`many`required`wait!(`$"rest-adapter";`KX_REST_ADDR;1b;0b;1b);
   `provides`env`wait!(`idp;`KX_IDP_ADDR;0b));
  ());

.res.role `name`kind`command`port`expose`image`provides`env`files!(
  `KEYCLOAK; `command; ("start-dev";"--import-realm";"--http-port";"$KEYCLOAK_PORT");
  `KEYCLOAK_PORT; `public; "$KEYCLOAK_IMAGE"; enlist `idp;
  `KEYCLOAK_ADMIN`KEYCLOAK_ADMIN_PASSWORD`KC_HOSTNAME_URL`KC_HOSTNAME_STRICT`KC_HTTP_ENABLED!(
    "admin";"admin";"http://localhost:$KEYCLOAK_PORT";"false";"true");
  enlist "$KX_AUTH_ENVOY_DIR/keycloak/realm-kx.json=/opt/keycloak/data/import/realm-kx.json");
