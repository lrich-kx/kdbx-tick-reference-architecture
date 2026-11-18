// @kind extension
// @name components/gpu/src/api-ext.q
// @fileoverview Adds GPU routing to dual-mode's search API: a .api.searchVec request that names the
// CAGRA index (CUVS_INDEX_NAME, cagra0 by default) goes out as the searchVecGpu target, which reaches
// only the GPU servers, since only a -cuvsServe HDB holds the graph in VRAM. It also checks the optional
// `searchParams dictionary against CAGRA's search-parameter keys and enums.
// @env CUVS_INDEX_NAME the name a request selects the GPU index by
// @see .api.searchTargetFor
// @see components/gpu/README.md

// The searchParams keys and enums are a deliberate duplicate of hdb-gpu-ext.q's
// .hdb.cuvs.i.SEARCHSPEC; keep the two in sync.

if[not `searchVec in key `.api; .ra.fatal["gpu api-ext.q needs the dual-mode component's gw-ext.q loaded first"]];

.api.cuvsIndexName:{$[0=count v:getenv x; `cagra0; `$v]}`CUVS_INDEX_NAME;
.api.cuvsSearchParamKeys:`max_queries`itopk_size`max_iterations`algo`team_size`search_width`min_iterations`thread_block_size`hashmap_mode`hashmap_min_bitlen`hashmap_max_fill_rate`num_random_samplings`rand_xor_mask`persistent`persistent_lifetime`persistent_device_usage;
.api.cuvsSearchAlgoEnum:`SINGLE_CTA`MULTI_CTA`MULTI_KERNEL`AUTO;
.api.cuvsHashmapModeEnum:`HASH`SMALL`AUTO_HASH;

// @desc Validate `searchParams (keys, enum values); string keys/values from JSON clients are
// normalised to symbols. Returns the params with the normalised dict.
.api.validateSearchParams:{[params]
    sp:params`searchParams;
    spk:$[11h=type key sp; key sp; `$key sp];
    unknown:spk except .api.cuvsSearchParamKeys;
    // plain ASCII in the messages: they travel through the MCP server
    if[count unknown; '"Unknown searchParams key(s): ",(" " sv string unknown)," - allowed: "," " sv string .api.cuvsSearchParamKeys];
    sp:spk!value sp;
    if[`algo in spk;
        if[10h=type sp`algo; sp[`algo]:`$sp`algo];
        if[not (sp`algo) in .api.cuvsSearchAlgoEnum; '"Invalid searchParams`algo - allowed: "," " sv string .api.cuvsSearchAlgoEnum]];
    if[`hashmap_mode in spk;
        if[10h=type sp`hashmap_mode; sp[`hashmap_mode]:`$sp`hashmap_mode];
        if[not (sp`hashmap_mode) in .api.cuvsHashmapModeEnum; '"Invalid searchParams`hashmap_mode - allowed: "," " sv string .api.cuvsHashmapModeEnum]];
    params[`searchParams]:sp;
    params
 };

// @desc Backend-aware ROUTING (not execution): the GPU index name selects the GPU target
.api.searchTargetFor:{[params] $[.api.cuvsIndexName~params`index; `searchVecGpu; `searchVec]};

// ROUTED target: under the core's synchronous dispatch the hdb tier's HDB is the designated GPU
// server; under query-scaling the GW skips this handler and the router places the target on a
// cuvsCapable worker, whose executor is .qp.handlers[`searchVecGpu] in src/qp-ext.q
.kxgw.addRoutedTarget[`searchVecGpu; {[p] .kxgw.i.one[`hdb; (`.hdb.search; p)]}];

.log.info["gpu: GPU search routing installed — index ",string[.api.cuvsIndexName]," -> target searchVecGpu"];
