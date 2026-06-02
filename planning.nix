# ── planning.nix ────────────────────────────────────────────────────────────
#
#  Pure planning + compilation. No `pkgs` dependency in the planning stage —
#  the result is inspectable data. Compilation needs `pkgs` and turns the
#  plan into a shell-script string.
#
#  Pipeline:
#    repos-tree ─[collectRepos]─▶ flat-list ─[resolveRepoDirs]─▶ with-dirs
#         ─[mkPlan]─▶ [Plan] ─[compilePlan pkgs]─▶ String  (shell)
#                              └─[planToJSON]──▶ String  (JSON)
#
#  Strategy slots in mkPlan (the part you customize):
#    • layout   : Layout         — how pathSegments + name map to a path
#    • mkPhases : Repo → [Phase] — what to do at each leaf
#
#  Plain English: walk the nested attrset to a flat list, compute each
#  repo's directory using a chosen layout strategy, and decide its phases
#  using a chosen mode strategy. Then either dump as JSON or compile to a
#  shell script.
#
{
  lib,
  phases,
  layouts,
}:
let
  # ── collectRepos ──────────────────────────────────────────────────────────
  #
  # Catamorphism:  [String] → Tree(AttrSet | [Repo]) → [{ path : [String], repo : Repo }]
  #
  # Folds the sum-type tree:
  #   - leaf (list)   ⇒ tag each repo with the accumulated key path
  #   - node (attrs)  ⇒ recurse, extending path by key
  #   - otherwise     ⇒ [] (identity of list monoid)
  #
  # Plain English: walks the nested attrset top-down, tracking which keys it
  # passed through. When it hits a list of repos, tags each repo with that
  # key path. Returns a flat list.
  #
  collectRepos =
    prefix: node:
    if builtins.isList node then
      map (repo: {
        path = prefix;
        inherit repo;
      }) node
    else if builtins.isAttrs node then
      lib.concatLists (lib.mapAttrsToList (key: val: collectRepos (prefix ++ [ key ]) val) node)
    else
      [ ];

  # ── resolveRepoDirs ───────────────────────────────────────────────────────
  #
  # Natural transformation:
  #   Layout → [{ path, repo }] → [{ dir, pathSegments, repo }]
  #
  # Functorial — preserves list structure while enriching each element with
  # a concrete `dir`. The layout strategy is the choice of *how* to compute
  # the path from (basePath, pathSegments, repo).
  #
  resolveRepoDirs =
    {
      basePath,
      layout,
      entries,
    }:
    map (
      entry: {
        dir = layout {
          inherit basePath;
          pathSegments = entry.path;
          inherit (entry) repo;
        };
        pathSegments = entry.path;
        inherit (entry) repo;
      }
    ) entries;

  # ── modes ────────────────────────────────────────────────────────────────
  #
  # Default mkPhases strategies. Each takes the phase constructors and
  # returns a function `Repo → [Phase]`.
  #
  # Algebraic form:  modes : { mode : String → (Repo → [Phase]) }
  #
  # Plain English: out-of-the-box recipes. The caller can use these or
  # write their own. mkPlan's `mkPhases` argument expects a `Repo → [Phase]`.
  #
  modes = {

    # Clone: pre_phases ++ [clone] ++ post_phases
    clone =
      repo:
      let
        gc = repo.git_clone or null;
      in
      if gc == null then
        [ ]
      else
        (gc.pre_phases or [ ])
        ++ [ (phases.mkClonePhase { depth = gc.depth or null; }) ]
        ++ (gc.post_phases or [ ]);

    # Sync: just fetch
    sync =
      repo:
      let
        gc = repo.git_clone or null;
      in
      if gc == null then
        [ ]
      else
        [ (phases.mkFetchPhase { depth = gc.depth or null; }) ];

    # Scaffold: terminal morphism — no phases, just makes the dir
    scaffold = _repo: [ ];
  };

  # ── mkPlan ────────────────────────────────────────────────────────────────
  #
  # Morphism:  PlanInput → [ExecutionPlan]
  # where
  #   ExecutionPlan = {
  #     name, origin, dir, pathSegments,
  #     phases : [Phase], hasClone : Bool, modeTag : String
  #   }
  #
  # Pure data — no shell generated yet. Inspectable, serializable, filterable.
  #
  # Plain English: given a repos tree, a basePath, a layout strategy, and a
  # phases strategy, produce one plan record per repo. Nothing runs yet.
  #
  mkPlan =
    {
      basePath,
      repos,
      layout ? layouts.nested,
      mkPhases ? modes.clone,
      modeTag ? "clone",
    }:
    let
      entries = resolveRepoDirs {
        inherit basePath layout;
        entries = collectRepos [ ] repos;
      };
    in
    map (
      entry:
      let
        r = entry.repo;
        phasesForRepo = mkPhases r;
      in
      {
        name = r.name;
        origin = r.origin or "";
        dir = entry.dir;
        pathSegments = entry.pathSegments;
        phases = phasesForRepo;
        hasClone = (r.git_clone or null) != null;
        inherit modeTag;
      }
    ) entries;

  # ── compilePlan ───────────────────────────────────────────────────────────
  #
  # Morphism:  pkgs → [ExecutionPlan] → String
  #
  # The compilation stage: invoke each Phase's `compile` thunk with pkgs,
  # then sequence the resulting store-path scripts inside an env-setting
  # subshell per repo.
  #
  # Monoid fold: concat shell fragments, "" as identity.
  #
  compilePlan =
    pkgs: plans:
    let
      compileEntry =
        plan:
        if !plan.hasClone && plan.phases == [ ] then
          ''echo "[${plan.modeTag}] SKIP ${plan.name} — no git_clone defined"''
        else if plan.phases == [ ] then
          ''
            echo "[${plan.modeTag}] SCAFFOLD ${plan.name} → ${plan.dir}"
            mkdir -p "${plan.dir}"
          ''
        else
          let
            compiledPhases = map (phase: phase.compile { inherit pkgs; }) plan.phases;
            phaseCommands = lib.concatMapStringsSep "\n" (script: ''
              echo "  -> running phase: ${script}"
              ${script}
            '') compiledPhases;
          in
          ''
            (
              export REPO_NAME="${plan.name}"
              export REPO_ORIGIN="${plan.origin}"
              export REPO_DIR="${plan.dir}"
              export REPO_PATH="${lib.concatStringsSep "/" plan.pathSegments}"
              echo "[${plan.modeTag}] ${plan.name} (''${REPO_PATH})"
              ${phaseCommands}
            )
          '';
    in
    lib.concatMapStringsSep "\n" compileEntry plans;

  # ── planToJSON ────────────────────────────────────────────────────────────
  #
  # Alternative compilation target: serialize the plan to JSON for tooling,
  # debugging, doc generation. Strips the non-serializable `compile` thunks.
  #
  planToJSON =
    plans:
    builtins.toJSON (
      map (plan: {
        inherit (plan)
          name
          dir
          hasClone
          ;
        mode = plan.modeTag;
        origin = plan.origin;
        path = lib.concatStringsSep "/" plan.pathSegments;
        phases = map (p: {
          inherit (p) tag;
          meta = p.meta;
        }) plan.phases;
      }) plans
    );
in
{
  inherit
    collectRepos
    resolveRepoDirs
    mkPlan
    compilePlan
    planToJSON
    modes
    ;
}
