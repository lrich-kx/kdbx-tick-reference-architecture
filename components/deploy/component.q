// components/deploy/component.q — manifest (pure data, one definition per line)
//
// Deployment templates: Dockerfiles, a Compose stack with one profile per component, a Helm
// chart whose blocks are gated by components.<name>.enabled, and AWS Terraform. They predate the
// resolver and still start each process through the bash launcher it replaced (core/scripts/lib/launch.sh).
// A packaging layer, not a runtime component: it adds no process, extends nothing, and `-components all`
// skips it.
.comp.name:`deploy;
.comp.requires:`symbol$();
.comp.version:"0.1.0";
.comp.core:"2.0.0";
.comp.modules:`symbol$();
