// components/<name>/component.q — component manifest and contract. The .comp.* fields below are read
// by the resolver and by tests/test_components.py, so keep each on one line with no expressions.
// The contract (ADDONS.md) follows them: .comp.defaults (each setting's default: a string, or a niladic
// function computed after the plain ones; the environment overrides both), the .comp.roles and .comp.extend
// tables, and .comp.catalog. A role's needs are @needs lines in its scripts' qdoc, from which
// core/scripts/catalog.sh generates needs.q beside this file. The resolver loads the file as q, with .comp.dir
// set to the component's directory.
//
//   name        the directory name
//   requires    other components this one needs (the dependency graph is a tree rooted at core)
//   version     this component's own semver (bump on any change to what it declares or exposes)
//   core        the core/VERSION it was written against; the resolver refuses the component
//               when the MAJOR differs from core/VERSION (contract break), minor/patch may lag
//   modules     KDB-X modules it `use`s or loads beyond the core's own (kx.log, kx.rest); only
//               KX-shipped `kx.*` names are allowed (kx.ai, kx.rest, kx.gpu, kx.cuvs, ...); stack.sh
//               checks each is installed (RA_SKIP_MODULE_CHECK=1 skips that), tests/test_components.py
//               cross-checks them against the sources
.comp.name:`template;
.comp.requires:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// .comp.defaults[`EXAMPLE_PORT]:"5020";
