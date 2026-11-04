// components/<name>/component.q — component manifest and contract. The .comp.* fields below are read
// by the launcher with sed and by tests/test_components.py, so keep each on one line with no expressions.
// The contract (ADDONS.md) follows them: .comp.defaults (each setting's default: a string, or a niladic
// function computed after the plain ones; the environment overrides both), the .comp.roles, .comp.needs and
// .comp.extend tables, and .comp.catalog. The resolver loads the file as q, with .comp.dir set to the
// component's directory. component.env is read only by the bash launcher, until it is retired.
//
//   name        the directory name
//   requires    other components this one needs (the dependency graph is a tree rooted at core)
//   processes   processes it launches (names as passed to -procName; scaled ones end in _N)
//   overrides   core processes whose behaviour it replaces through -role / reassignment
//   extends     core processes it adds code to through extension files
//   env         variables its component.env defines
//   tiers       GW query tiers it registers (also appended to .catalog.tiers)
//   version     this component's own semver (bump on any change to what it declares or exposes)
//   core        minimum core/VERSION it was built against; the launcher refuses the component
//               when the MAJOR differs from core/VERSION (contract break), minor/patch may lag
//   modules     KDB-X modules it `use`s or loads beyond the core's own (kx.log, kx.rest); only
//               KX-shipped `kx.*` names are allowed (kx.ai, kx.rest, kx.gpu, kx.cuvs, ...), the
//               launcher checks each is installed under $QHOME/mod/kx (RA_SKIP_MODULE_CHECK=1
//               skips that), tests/test_components.py cross-checks them against the sources
.comp.name:`template;
.comp.requires:`symbol$();
.comp.processes:`symbol$();
.comp.overrides:`symbol$();
.comp.extends:`symbol$();
.comp.env:`symbol$();
.comp.tiers:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// .comp.defaults[`EXAMPLE_PORT]:"5020";
