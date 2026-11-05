// components/deploy/component.q — manifest (pure data, one definition per line)
//
// Deployment extras beside the rendered stack (core/scripts/render.q renders Compose and Helm): the
// enrichment and MCP job images, GPU time-slicing for a cluster, and AWS Terraform. A packaging layer, not a
// runtime component: it adds no process, extends nothing, and `-components all` skips it.
.comp.name:`deploy;
.comp.requires:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();
