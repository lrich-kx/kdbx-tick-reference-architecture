// empty-image fixture: an extension of the core RTE whose image is a setting that defaults to empty, as an
// add-on's optional image does. Empty means the renderer's -image, so stack.json carries no image for RTE.
.comp.name:`$"empty-image";
.comp.core:"1.0.0";
.comp.extend:flip `role`image!flip enlist (`RTE; "$EMPTY_IMAGE");
.comp.defaults:enlist[`EMPTY_IMAGE]!enlist "";
