# ── repo.nix ────────────────────────────────────────────────────────────────
#
#  The Repo type — the leaf of the universe-of-discourse — and smart
#  constructors for the supported services.
#
#  Algebraic form:
#    Repo = {
#      name        : String          -- on-disk name; also identifies the leaf
#      origin      : String          -- clone URL (already resolved)
#      service     : Maybe String    -- "github" | "bitbucket" | … | "raw"
#      owner       : Maybe String    -- whatever owner-equivalent the service has
#      description : Maybe String
#      git_clone   : Maybe CloneCfg  -- absent ⇒ tracked but skipped
#    }
#    CloneCfg = {
#      depth       : Maybe Nat
#      pre_phases  : [Phase]
#      post_phases : [Phase]
#    }
#
#  Plain English: a Repo is one record describing one repository. The clone
#  URL is already a string (the smart constructors handle the per-service
#  arithmetic). Without a `git_clone` field, the repo is in the tree for
#  reference / docs only and clone/sync skip it.
#
{ lib, origins }:
let
  # ── repoType ──────────────────────────────────────────────────────────────
  #
  # Submodule type — gives consumers option-system validation and good
  # error messages when they hand-write Repo records instead of using a
  # smart constructor.
  #
  repoType = lib.types.submodule {
    options = {
      name = lib.mkOption {
        type = lib.types.str;
        description = "Directory name for the repo (final path segment).";
      };
      origin = lib.mkOption {
        type = lib.types.str;
        description = "Fully-resolved clone URL (ssh or https).";
      };
      service = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Service tag — set by smart constructors. Used by layout strategies.";
      };
      owner = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Owner / org / workspace — set by smart constructors. Used by layout strategies.";
      };
      description = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional free-form description.";
      };
      git_clone = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule {
          options = {
            depth = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = "Shallow-clone depth. null ⇒ full clone.";
            };
            pre_phases = lib.mkOption {
              type = lib.types.listOf lib.types.attrs;
              default = [ ];
              description = "Phases to run before the clone/fetch phase.";
            };
            post_phases = lib.mkOption {
              type = lib.types.listOf lib.types.attrs;
              default = [ ];
              description = "Phases to run after the clone/fetch phase.";
            };
          };
        });
        default = null;
        description = ''
          Clone configuration. If null, the repo is tracked in the tree but
          all phase pipelines skip it (it shows up in scaffold/docs only).
        '';
      };
    };
  };

  # ── reposTreeType ─────────────────────────────────────────────────────────
  #
  # Recursive type: a tree whose leaves are lists of Repo.
  #
  # Recursive form:  Tree = AttrsOf (Tree | [Repo])
  #
  # The catamorphism in planning.nix folds over exactly this shape.
  #
  reposTreeType =
    let
      leaf = lib.types.listOf repoType;
      node = lib.types.attrsOf (lib.types.either leaf node);
    in
    node;

  # ── Smart constructor scaffolding ─────────────────────────────────────────
  #
  # Each `mk<Service>Repo` is a thin smart constructor:
  #   1. resolves the URL via the origins registry,
  #   2. tags `service` and `owner` for layout strategies,
  #   3. forwards optional fields verbatim.
  #
  # The result is a Repo record that satisfies `repoType`.
  #
  # The `git_clone` argument defaults to an empty config so the repo IS
  # cloned by default. Pass `git_clone = null` for a doc-only entry.
  #
  emptyClone = { };

  mkRepoCommon =
    {
      service,
      owner,
      name,
      origin,
      description ? null,
      git_clone ? emptyClone,
    }:
    {
      inherit
        name
        origin
        service
        owner
        description
        git_clone
        ;
    };
in
{
  inherit repoType reposTreeType;

  # ── mkGithubRepo ──────────────────────────────────────────────────────────
  #
  # Constructor:  GithubSpec → Repo
  #
  # Plain English: the easy path. Hand it owner+repo (and optionally
  # protocol/git_clone/description) and you get back a fully-tagged Repo.
  #
  # Example:
  #   mkGithubRepo { owner = "NixOS"; repo = "nixpkgs"; }
  #
  mkGithubRepo =
    {
      owner,
      repo,
      protocol ? "ssh",
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "github";
      inherit owner description git_clone;
      name = repo;
      origin = origins.github { inherit owner repo protocol; };
    };

  # ── mkBitbucketRepo ───────────────────────────────────────────────────────
  #
  # Constructor:  BitbucketSpec → Repo
  #
  # Note: `workspace` is Bitbucket's owner equivalent; it's stored on the
  # Repo as `owner` so layout strategies don't need to special-case services.
  #
  mkBitbucketRepo =
    {
      workspace,
      repo,
      protocol ? "ssh",
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "bitbucket";
      owner = workspace;
      inherit description git_clone;
      name = repo;
      origin = origins.bitbucket { inherit workspace repo protocol; };
    };

  # ── mkGitlabRepo ──────────────────────────────────────────────────────────
  #
  # Constructor:  GitlabSpec → Repo
  #
  # `host` defaults to gitlab.com; override for self-hosted instances.
  #
  mkGitlabRepo =
    {
      owner,
      repo,
      host ? "gitlab.com",
      protocol ? "ssh",
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "gitlab";
      inherit owner description git_clone;
      name = repo;
      origin = origins.gitlab {
        inherit
          owner
          repo
          host
          protocol
          ;
      };
    };

  # ── mkSourcehutRepo ───────────────────────────────────────────────────────
  mkSourcehutRepo =
    {
      owner,
      repo,
      protocol ? "ssh",
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "sourcehut";
      inherit owner description git_clone;
      name = repo;
      origin = origins.sourcehut { inherit owner repo protocol; };
    };

  # ── mkCodebergRepo ────────────────────────────────────────────────────────
  mkCodebergRepo =
    {
      owner,
      repo,
      protocol ? "ssh",
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "codeberg";
      inherit owner description git_clone;
      name = repo;
      origin = origins.codeberg { inherit owner repo protocol; };
    };

  # ── mkRawRepo ─────────────────────────────────────────────────────────────
  #
  # Constructor:  RawSpec → Repo
  #
  # Escape hatch: you supply the full clone URL yourself. `owner` is optional
  # and only used if you want byOwner layouts to group it sensibly.
  #
  # Example:
  #   mkRawRepo { name = "weird"; url = "ssh://git@vpn.internal/x/y.git"; }
  #
  mkRawRepo =
    {
      name,
      url,
      owner ? null,
      description ? null,
      git_clone ? emptyClone,
    }:
    mkRepoCommon {
      service = "raw";
      inherit
        name
        owner
        description
        git_clone
        ;
      origin = origins.raw { inherit url; };
    };
}
