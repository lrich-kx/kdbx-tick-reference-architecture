/ STUB of the real kx-auth envoy-gateway demo's early file. The real one, in the GW process, BEFORE core/src/gw.q
/ loads its analytics (stage `early, RA_EXT_EARLY_GW):
/   - loads kx.auth, kx.rbac, kx.aimeta, assigning the .kx.auth / .kx.rbac globals, because the analytics
/     are .kx.auth.protect-wrapped at definition;
/   - configures the grant store.
/ Nothing is executed here; the fixture exists to exercise the resolver's extension contract.
