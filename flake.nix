# ══════════════════════════════════════════════════════════════════════════════ #
#  nix_git_clone — service-agnostic declarative git repository tree management   #
#                                                                                #
#  Two-layer split:                                                              #
#    • Pure layer (no pkgs): phase ADT, origins, layouts, planning, repo types.  #
#    • Per-system layer    : compiles plans into CLI tools + activation scripts. #
#                                                                                #
#  Public surface (the algebra you compose against):                             #
#    lib.phases              — phase constructors (Clone | Fetch | Script | …)   #
#    lib.origins             — service → URL resolvers (github, bitbucket, …)   #
#    lib.layouts             — directory layout strategies (nested, flat, …)    #
#    lib.modes               — default mkPhases strategies (clone, sync, …)     #
#    lib.repoType            — submodule type for one Repo                       #
#    lib.reposTreeType       — submodule type for the whole tree                 #
#    lib.mkGithubRepo, …     — smart constructors (the easy path)               #
#    lib.mkPlan              — Tree → [Plan]                                    #
#    lib.compilePlan         — pkgs → [Plan] → String                           #
#    lib.planToJSON          — [Plan] → String                                  #
#    lib.mkRepoClone/Sync/…  — high-level package builders (need pkgs)          #
#                                                                                #
#  Sane default for GitHub:                                                      #
#    A consumer who wants the easy path uses `mkGithubRepo` at the leaves, the   #
#    default `layouts.nested`, and the default `modes.clone` — nothing else      #
#    needs to be set. Mixing services is just using a different smart            #
#    constructor at any leaf.                                                    #
# ══════════════════════════════════════════════════════════════════════════════ #
{
  description = "Service-agnostic declarative git repository tree management — clone, sync, scaffold via composable phase pipelines";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      lib = nixpkgs.lib;

      # ── forEachSystem ──────────────────────────────────────────────────────
      #
      # Universal quantifier:  ∀ system. f(pkgs_system)
      #
      # No flake-utils, per project convention. Self-contained.
      #
      forEachSystem =
        f:
        lib.genAttrs lib.systems.flakeExposed (
          system: f nixpkgs.legacyPackages.${system}
        );

      # ══════════════════════════════════════════════════════════════════════ #
      #  PURE LAYER — instantiated once, no pkgs needed                       #
      # ══════════════════════════════════════════════════════════════════════ #

      phases = import ./phases.nix { inherit lib; };
      origins = import ./origins.nix { inherit lib; };
      layouts = import ./layouts.nix { inherit lib; };
      repoMod = import ./repo.nix { inherit lib origins; };

      planning = import ./planning.nix {
        inherit lib phases layouts;
      };

      # ── publicLib ─────────────────────────────────────────────────────────
      #
      # The exported algebra — every pure function consumers might want.
      #
      publicLib = {
        inherit phases origins layouts;
        inherit (planning)
          collectRepos
          resolveRepoDirs
          mkPlan
          compilePlan
          planToJSON
          modes
          ;
        inherit (repoMod)
          repoType
          reposTreeType
          mkGithubRepo
          mkBitbucketRepo
          mkGitlabRepo
          mkSourcehutRepo
          mkCodebergRepo
          mkRawRepo
          ;

        # ── High-level package builders ────────────────────────────────────
        #
        # These bundle plan + compile + writeShellScriptBin into one call,
        # for consumers who just want a CLI without touching the lower layers.
        #
        # Morphism:  { pkgs, basePath, repos, layout?, mkPhases? } → Derivation
        #
        mkRepoClone =
          {
            pkgs,
            basePath,
            repos,
            layout ? layouts.nested,
            mkPhases ? planning.modes.clone,
            name ? "repos-clone",
          }:
          let
            plan = planning.mkPlan {
              inherit
                basePath
                repos
                layout
                mkPhases
                ;
              modeTag = "clone";
            };
          in
          pkgs.writeShellScriptBin name ''
            set -euo pipefail
            export PATH="${
              lib.makeBinPath [
                pkgs.git
                pkgs.coreutils
              ]
            }:$PATH"
            echo "=== ${name}: cloning repository tree ==="
            ${planning.compilePlan pkgs plan}
            echo "=== ${name}: done ==="
          '';

        mkRepoSync =
          {
            pkgs,
            basePath,
            repos,
            layout ? layouts.nested,
            mkPhases ? planning.modes.sync,
            name ? "repos-sync",
          }:
          let
            plan = planning.mkPlan {
              inherit
                basePath
                repos
                layout
                mkPhases
                ;
              modeTag = "sync";
            };
          in
          pkgs.writeShellScriptBin name ''
            set -euo pipefail
            export PATH="${
              lib.makeBinPath [
                pkgs.git
                pkgs.coreutils
              ]
            }:$PATH"
            echo "=== ${name}: syncing all repositories ==="
            ${planning.compilePlan pkgs plan}
            echo "=== ${name}: done ==="
          '';

        mkRepoScaffold =
          {
            pkgs,
            basePath,
            repos,
            layout ? layouts.nested,
            mkPhases ? planning.modes.scaffold,
            name ? "repos-scaffold",
          }:
          let
            plan = planning.mkPlan {
              inherit
                basePath
                repos
                layout
                mkPhases
                ;
              modeTag = "scaffold";
            };
          in
          pkgs.writeShellScriptBin name ''
            set -euo pipefail
            echo "=== ${name}: creating directory structure ==="
            ${planning.compilePlan pkgs plan}
            echo "=== ${name}: done ==="
          '';

        # ── Activation script string (for home.activation entries) ─────────
        mkRepoCloneActivation =
          {
            pkgs,
            basePath,
            repos,
            layout ? layouts.nested,
            mkPhases ? planning.modes.clone,
          }:
          let
            plan = planning.mkPlan {
              inherit
                basePath
                repos
                layout
                mkPhases
                ;
              modeTag = "clone";
            };
          in
          planning.compilePlan pkgs plan;
      };

      # ══════════════════════════════════════════════════════════════════════ #
      #  PER-SYSTEM LAYER — needs pkgs                                        #
      # ══════════════════════════════════════════════════════════════════════ #

      perSystem =
        pkgs:
        let
          # ── Demo data ────────────────────────────────────────────────────
          #
          # Tiny universe used by demo packages + checks. Shows mixed-service
          # usage: one GitHub leaf and one raw leaf in the same tree, with a
          # nested group too.
          #
          demoRepos = {
            personal = [
              (publicLib.mkGithubRepo {
                owner = "NixOS";
                repo = "nixpkgs";
                git_clone = {
                  depth = 1;
                  pre_phases = [ ];
                  post_phases = [
                    phases.mkNullBranchPhase
                    phases.mkSwitchNullPhase
                  ];
                };
              })
            ];
            work = {
              tools = [
                (publicLib.mkRawRepo {
                  name = "internal-thing";
                  url = "git@example.com:internal/thing.git";
                })
              ];
            };
          };

          demoBasePath = "$HOME/repos";

          # Build the three default plans against the demo data
          clonePlan = planning.mkPlan {
            basePath = demoBasePath;
            repos = demoRepos;
            modeTag = "clone";
          };
          syncPlan = planning.mkPlan {
            basePath = demoBasePath;
            repos = demoRepos;
            mkPhases = planning.modes.sync;
            modeTag = "sync";
          };
          scaffoldPlan = planning.mkPlan {
            basePath = demoBasePath;
            repos = demoRepos;
            mkPhases = planning.modes.scaffold;
            modeTag = "scaffold";
          };

          mkBinApp = drv: bin: {
            type = "app";
            program = "${drv}/bin/${bin}";
          };

          scripts = {
            repos-clone = publicLib.mkRepoClone {
              inherit pkgs;
              basePath = demoBasePath;
              repos = demoRepos;
            };
            repos-sync = publicLib.mkRepoSync {
              inherit pkgs;
              basePath = demoBasePath;
              repos = demoRepos;
            };
            repos-scaffold = publicLib.mkRepoScaffold {
              inherit pkgs;
              basePath = demoBasePath;
              repos = demoRepos;
            };
            repos-plan = pkgs.writeShellScriptBin "repos-plan" ''
              set -euo pipefail
              cat <<'PLAN_EOF'
              ${planning.planToJSON clonePlan}
              PLAN_EOF
            '';
            default = pkgs.writeShellScriptBin "repos-help" ''
              cat <<'EOF'
              nix_git_clone — service-agnostic git repository tree management

              Demo commands (built against an example universe):
                repos-clone     Clone the demo tree
                repos-sync      Fetch the demo tree
                repos-scaffold  Create directory layout only
                repos-plan      Dump the clone plan as JSON
                repos-help      This message

              Consume as a library / module from your own flake — see flake outputs
              `lib`, `homeManagerModules.default`, `darwinModules.default`,
              `nixosModules.default`.
              EOF
            '';
          };
        in
        {
          packages = scripts;
          apps = {
            clone = mkBinApp scripts.repos-clone "repos-clone";
            sync = mkBinApp scripts.repos-sync "repos-sync";
            scaffold = mkBinApp scripts.repos-scaffold "repos-scaffold";
            plan = mkBinApp scripts.repos-plan "repos-plan";
            default = mkBinApp scripts.default "repos-help";
          };
          devShells.default = pkgs.mkShell {
            packages = builtins.attrValues scripts;
          };

          # ── Checks ────────────────────────────────────────────────────────
          #
          # Build-time assertions over the algebra's invariants. Run with
          # `nix flake check`.
          #
          checks = {
            plan-structure = pkgs.runCommand "check-plan-structure" { } ''
              echo "Validating plan structure..."
              echo '${planning.planToJSON clonePlan}'    | ${pkgs.jq}/bin/jq . > /dev/null
              echo '${planning.planToJSON syncPlan}'     | ${pkgs.jq}/bin/jq . > /dev/null
              echo '${planning.planToJSON scaffoldPlan}' | ${pkgs.jq}/bin/jq . > /dev/null

              SCAFFOLD_PHASES=$(echo '${planning.planToJSON scaffoldPlan}' \
                | ${pkgs.jq}/bin/jq '[.[].phases[]] | length')
              [ "$SCAFFOLD_PHASES" = "0" ] \
                || (echo "FAIL: scaffold should have 0 phases" && exit 1)

              echo "All plan structure checks passed"
              touch $out
            '';

            phases-compile = pkgs.runCommand "check-phases-compile" { } ''
              echo "Validating phase compilation..."
              test -f ${phases.mkNullBranchPhase.compile { inherit pkgs; }}
              test -f ${phases.mkSwitchNullPhase.compile { inherit pkgs; }}
              test -f ${(phases.mkClonePhase { depth = 1; }).compile { inherit pkgs; }}
              test -f ${(phases.mkClonePhase { }).compile { inherit pkgs; }}
              test -f ${(phases.mkFetchPhase { depth = 1; }).compile { inherit pkgs; }}
              test -f ${(phases.mkScriptPhase "test" "echo hello").compile { inherit pkgs; }}
              test -f ${(phases.mkDescriptionPhase { content = "x"; }).compile { inherit pkgs; }}
              echo "All phase compilation checks passed"
              touch $out
            '';

            origins-resolve = pkgs.runCommand "check-origins-resolve" { } ''
              echo "Validating origin resolvers..."
              [ "${origins.github { owner = "a"; repo = "b"; }}" = "git@github.com:a/b.git" ]
              [ "${origins.github { owner = "a"; repo = "b"; protocol = "https"; }}" = "https://github.com/a/b.git" ]
              [ "${origins.bitbucket { workspace = "w"; repo = "b"; }}" = "git@bitbucket.org:w/b.git" ]
              [ "${origins.gitlab { owner = "g/sub"; repo = "p"; }}" = "git@gitlab.com:g/sub/p.git" ]
              [ "${origins.raw { url = "ssh://x/y.git"; }}" = "ssh://x/y.git" ]
              echo "All origin resolver checks passed"
              touch $out
            '';
          };
        };

      # ── mkOptionsFor ──────────────────────────────────────────────────────
      #
      # Shared option declarations for the three modules (HM, darwin, NixOS).
      # Keeps the option type tight via reposTreeType.
      #
      mkOptions = lib': {
        enable = lib'.mkEnableOption "declarative git repository tree management (nix_git_clone)";

        basePath = lib'.mkOption {
          type = lib'.types.str;
          default = "$HOME/repos";
          description = "Base directory for the repository tree. Expanded at runtime.";
        };

        repos = lib'.mkOption {
          type = publicLib.reposTreeType;
          default = { };
          description = ''
            Nested attrset of repository definitions. Leaves are lists of Repo
            records — use the smart constructors from `lib.mk<Service>Repo` or
            hand-build records matching `lib.repoType`.
          '';
        };

        layout = lib'.mkOption {
          type = lib'.types.functionTo lib'.types.str;
          default = publicLib.layouts.nested;
          defaultText = lib'.literalExpression "layouts.nested";
          description = ''
            Directory layout strategy. Pick one from `lib.layouts` or supply
            your own `{ basePath, pathSegments, repo }: String`.
          '';
        };

        mkPhases = lib'.mkOption {
          type = lib'.types.functionTo (lib'.types.listOf lib'.types.attrs);
          default = publicLib.modes.clone;
          defaultText = lib'.literalExpression "modes.clone";
          description = ''
            Per-repo phase strategy. `Repo → [Phase]`. Pick one from
            `lib.modes` or supply your own.
          '';
        };
      };

      # ── Module factories (HM / darwin / NixOS share the same shape) ──────
      mkSystemModule =
        {
          packagesPath,
        }:
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          cfg = config.programs.nix-git-clone;
        in
        {
          options.programs.nix-git-clone = mkOptions lib;

          config = lib.mkIf cfg.enable (
            lib.setAttrByPath packagesPath [
              (publicLib.mkRepoClone {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  mkPhases
                  ;
              })
              (publicLib.mkRepoSync {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  ;
                mkPhases = publicLib.modes.sync;
              })
              (publicLib.mkRepoScaffold {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  ;
                mkPhases = publicLib.modes.scaffold;
              })
            ]
          );
        };
    in
    {
      # ── Per-system outputs ────────────────────────────────────────────────
      packages = forEachSystem (pkgs: (perSystem pkgs).packages);
      apps = forEachSystem (pkgs: (perSystem pkgs).apps);
      devShells = forEachSystem (pkgs: (perSystem pkgs).devShells);
      checks = forEachSystem (pkgs: (perSystem pkgs).checks);

      # ── System-independent lib ────────────────────────────────────────────
      lib = publicLib;

      # ── Home Manager module ───────────────────────────────────────────────
      #
      # Adds activation + CLI tools. Activation is opt-in via enableActivation.
      #
      homeManagerModules.default =
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          cfg = config.programs.nix-git-clone;
        in
        {
          options.programs.nix-git-clone = (mkOptions lib) // {
            enableActivation = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Auto-clone repos on `home-manager switch`.";
            };
            enableCliTools = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Install repos-clone/sync/scaffold into home.packages.";
            };
          };

          config = lib.mkIf cfg.enable {
            home.activation.nixGitClone = lib.mkIf cfg.enableActivation (
              lib.hm.dag.entryAfter [ "writeBoundary" ] (
                publicLib.mkRepoCloneActivation {
                  inherit pkgs;
                  inherit (cfg)
                    basePath
                    repos
                    layout
                    mkPhases
                    ;
                }
              )
            );

            home.packages = lib.optionals cfg.enableCliTools [
              (publicLib.mkRepoClone {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  mkPhases
                  ;
              })
              (publicLib.mkRepoSync {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  ;
                mkPhases = publicLib.modes.sync;
              })
              (publicLib.mkRepoScaffold {
                inherit pkgs;
                inherit (cfg)
                  basePath
                  repos
                  layout
                  ;
                mkPhases = publicLib.modes.scaffold;
              })
            ];
          };
        };

      # ── Darwin module ─────────────────────────────────────────────────────
      darwinModules.default = mkSystemModule {
        packagesPath = [
          "environment"
          "systemPackages"
        ];
      };

      # ── NixOS module ──────────────────────────────────────────────────────
      nixosModules.default = mkSystemModule {
        packagesPath = [
          "environment"
          "systemPackages"
        ];
      };
    };
}
