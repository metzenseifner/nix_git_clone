# ── phases.nix ──────────────────────────────────────────────────────────────
#
#  Phase ADT — the algebra of repo-setup steps.
#
#  Algebraic form:
#    Phase = Clone Config | Fetch Config | Script Config | NullBranch | ...
#
#  Each constructor returns a tagged record:
#    { tag : String , meta : AttrSet , compile : Env → StorePath }
#
#  `compile` is a deferred morphism — a thunk over { pkgs, ... }. The pure
#  layer never calls it; the per-system compilation layer (see planning.nix)
#  invokes it once pkgs is available.
#
#  Plain English: a Phase is a *recipe* for one step (clone, fetch, script).
#  It carries enough metadata to be inspected / serialized, and a function
#  that produces the actual shell snippet when given a package set.
#
{ lib }:
rec {

  # ── mkClonePhase ──────────────────────────────────────────────────────────
  #
  # Constructor:  { depth : Maybe Nat } → Phase
  #
  # Plain English: clone with --no-checkout (optionally shallow). Idempotent —
  # the compiled script checks for an existing repo first.
  #
  mkClonePhase =
    { depth ? null }:
    {
      tag = "clone";
      meta = { inherit depth; };
      compile =
        { pkgs, ... }:
        let
          depthFlag = lib.optionalString (depth != null) "--depth ${toString depth}";
        in
        pkgs.writeShellScript "phase-clone" ''
          set -euo pipefail
          : "''${REPO_ORIGIN:?}" "''${REPO_DIR:?}"

          if [ -d "$REPO_DIR/.git" ] || [ -f "$REPO_DIR/HEAD" ]; then
            echo "[clone] Already exists: $REPO_DIR — skipping"
            exit 0
          fi

          mkdir -p "$REPO_DIR"
          ${pkgs.git}/bin/git clone --no-checkout ${depthFlag} \
            "$REPO_ORIGIN" "$REPO_DIR"
        '';
    };

  # ── mkFetchPhase ──────────────────────────────────────────────────────────
  #
  # Constructor:  { depth : Maybe Nat } → Phase
  #
  # The sync counterpart to Clone — same domain signature in pipeline position.
  #
  # Plain English: fetch all remotes for an already-cloned repo.
  #
  mkFetchPhase =
    { depth ? null }:
    {
      tag = "fetch";
      meta = { inherit depth; };
      compile =
        { pkgs, ... }:
        let
          depthFlag = lib.optionalString (depth != null) "--depth=${toString depth}";
        in
        pkgs.writeShellScript "phase-fetch" ''
          set -euo pipefail
          : "''${REPO_DIR:?}"

          if [ ! -d "$REPO_DIR/.git" ] && [ ! -f "$REPO_DIR/HEAD" ]; then
            echo "[fetch] Not cloned yet: $REPO_DIR — skipping"
            exit 0
          fi

          echo "[fetch] $REPO_DIR"
          ${pkgs.git}/bin/git -C "$REPO_DIR" fetch --all --prune ${depthFlag}
        '';
    };

  # ── mkScriptPhase ─────────────────────────────────────────────────────────
  #
  # Constructor:  String → String → Phase
  #               name     body
  #
  # The free/universal lift — wraps any shell snippet into the phase algebra.
  # Analogous to `pure`/`return`: lifts an arbitrary effect into Phase.
  #
  # Plain English: escape hatch for custom steps. Body has access to all
  # REPO_* environment variables.
  #
  mkScriptPhase = name: script: {
    tag = "script";
    meta = { inherit name; };
    compile =
      { pkgs, ... }:
      pkgs.writeShellScript "phase-${name}" ''
        set -euo pipefail
        : "''${REPO_ORIGIN:?}" "''${REPO_DIR:?}" "''${REPO_NAME:?}" "''${REPO_PATH:?}"
        ${script}
      '';
  };

  # ── mkNullBranchPhase ─────────────────────────────────────────────────────
  #
  # Constructor:  Unit → Phase
  #
  # A constant morphism — always produces the same effect. Constructs a
  # detached "null" orphan branch via raw git plumbing so the working tree
  # has no real branch checked out (freeing all branches for worktrees).
  #
  # Plain English: builds a tiny commit with a placeholder tree and points
  # a branch called `null` at it. Self-contained — no temp files needed.
  #
  mkNullBranchPhase = {
    tag = "null-branch";
    meta = { };
    compile =
      { pkgs, ... }:
      pkgs.writeShellScript "phase-null-branch" ''
        set -euo pipefail
        : "''${REPO_DIR:?}" "''${REPO_NAME:?}"

        cd "$REPO_DIR"

        if ${pkgs.git}/bin/git show-ref --verify --quiet refs/heads/null; then
          echo "[null] Branch 'null' exists, skipping"
          exit 0
        fi

        echo "[null] Creating null branch in $REPO_NAME"

        empty_hash=$(printf "" | ${pkgs.git}/bin/git hash-object -t blob -w --stdin)
        branches_dir_hash=$(printf '100644 blob %s\t.placeholder' "$empty_hash" \
          | ${pkgs.git}/bin/git mktree)
        ignore_hash=$(printf 'branches/\n' | ${pkgs.git}/bin/git hash-object -t blob -w --stdin)
        tree_hash=$(printf '100644 blob %s\t.gitignore\n040000 tree %s\tbranches' \
          "$ignore_hash" "$branches_dir_hash" | ${pkgs.git}/bin/git mktree)
        commit_hash=$(${pkgs.git}/bin/git commit-tree "$tree_hash" -m 'null branch')
        ${pkgs.git}/bin/git branch null "$commit_hash"
      '';
  };

  # ── mkSwitchNullPhase ─────────────────────────────────────────────────────
  #
  # Constructor:  Unit → Phase
  #
  # Endomorphism on HEAD — moves HEAD to the `null` branch.
  # Sequencing invariant: must come after mkNullBranchPhase.
  #
  mkSwitchNullPhase = {
    tag = "switch-null";
    meta = { };
    compile =
      { pkgs, ... }:
      pkgs.writeShellScript "phase-switch-null" ''
        set -euo pipefail
        : "''${REPO_DIR:?}" "''${REPO_NAME:?}"

        cd "$REPO_DIR"

        if ! ${pkgs.git}/bin/git show-ref --verify --quiet refs/heads/null; then
          echo "[switch-null] Branch 'null' does not exist, skipping"
          exit 0
        fi

        echo "[null] Switching to null branch in $REPO_NAME"
        ${pkgs.git}/bin/git switch null
      '';
  };

  # ── mkDescriptionPhase ────────────────────────────────────────────────────
  #
  # Constructor:  { content : String } → Phase
  #
  # Plain English: write a description.md file at the repo root.
  #
  mkDescriptionPhase =
    { content }:
    {
      tag = "description";
      meta = { inherit content; };
      compile =
        { pkgs, ... }:
        pkgs.writeShellScript "phase-description" ''
          set -euo pipefail
          : "''${REPO_DIR:?}" "''${REPO_NAME:?}"

          cat > "$REPO_DIR/description.md" <<'DESCRIPTION_EOF'
          ${content}
          DESCRIPTION_EOF
        '';
    };
}
