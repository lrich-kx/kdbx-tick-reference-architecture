# Add-on fixtures

What the resolver writes about a stack with an add-on (`viz/test/addon.test.ts`), recorded with the host's paths
replaced.

- `stack.json` is `resolve.q -components intraday-writedown -extra tests/resolver/fixtures/probe`: the probe add-on
  adds `PROBE` and extends `GW`, and `addons` names its directory.
- `refusal-pin.json` is the `refusal.json` of an add-on written against another core major (the Envoy add-on on
  iw), and `refusal-stale.json` that of the probe add-on with a qdoc header changed since its `needs.q` was
  generated. Both are without their `stack` (the stack less the add-on), which the test takes from the iw stack.
