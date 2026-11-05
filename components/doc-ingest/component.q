// components/doc-ingest/component.q — manifest (pure data, one definition per line)
//
// Document ingest: a resident listener (INGEST) that accepts documents from an external RAG
// pipeline over the NVIDIA `.rag.*` q-IPC protocol (createCollection / insert / search /
// listCollections, explicit errors for the unsupported operations), tokenizes on write with
// the embedding model's tokenizer through pykx, writes content then vectors into today's
// partitions through the batch-ingest splay primitives, and refreshes every HDB's indexes
// incrementally, writer first. No core process is extended.
.comp.name:`$"doc-ingest";
.comp.requires:enlist `$"dual-mode";
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// Settings. INGEST_TOKENIZE=1 tokenizes each chunk on write with
// the EMBED_MODEL tokenizer (BM25 sees ingested documents), through INGEST_PYTHON's pykx; PYKX_Q names another
// pykx.q (e.g. $QHOME/pykx.q). When tokenizing fails the listener runs dense-only.
.comp.defaults[`INGEST_PORT]:"5020";                 // the .rag.* listener (5018/5019 are query-scaling's)
.comp.defaults[`INGEST_TOKENIZE]:"1";
.comp.defaults[`INGEST_PYTHON]:{[] $[count p:.res.env`DM_PYTHON;p;"$RA_HOME/components/dual-mode/.venv/bin/python"]};
.comp.defaults[`PYKX_Q]:"";
// INGEST's image: the RA's app-pykx target (core/scripts/render/docker), FROM kdbx-pykx. Pin a registry tag here.
.comp.defaults[`PYKX_IMAGE]:"kdbx-ra:app-pykx";

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// The listener refreshes every HDB registered with the TP (core HDB plus any worker HDBs, including one added
// later), reading the TP's list when it refreshes, and searches through the gateway.
// It splays content and vectors into HDB_DIR itself (.hdbw.savePart), so it declares that write: the
// single-writer check flags it against the RDB.
.comp.roles:flip `name`script`port`args`writes`image!flip enlist
  (`INGEST; "components/doc-ingest/src/ingest.q"; `INGEST_PORT; ("-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR"); enlist `HDB_DIR; "$PYKX_IMAGE");
.comp.needs:flip `role`arg`provides`many!flip (
  (`INGEST; "-tpPort";  `tickerplant;  0b);
  (`INGEST; "-gwPort";  `gateway;      0b));
