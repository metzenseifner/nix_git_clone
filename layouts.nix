# ── layouts.nix ─────────────────────────────────────────────────────────────
#
#  Directory layout strategies — the morphism from (basePath, pathSegments,
#  repo) to a concrete filesystem path.
#
#  Algebraic form:
#    Layout = { basePath : String, pathSegments : [String], repo : Repo } → String
#
#  This is a strategy slot: the caller picks (or writes) a Layout to control
#  whether the filesystem mirrors the attrset nesting, is flattened, or is
#  reshaped along some other dimension (e.g. by service, by owner).
#
#  Plain English: the universe-of-discourse is structured the way the human
#  thinks about repos. The on-disk layout may want to be different. Layouts
#  decouple the two.
#
{ lib }:
{
  # ── nested ────────────────────────────────────────────────────────────────
  #
  # The default: mirror the attrset path verbatim under basePath.
  #
  # Example:
  #   basePath     = "$HOME/repos"
  #   pathSegments = [ "work" "platform" ]
  #   repo.name    = "ingest"
  # ⇒ "$HOME/repos/work/platform/ingest"
  #
  nested =
    {
      basePath,
      pathSegments,
      repo,
    }:
    lib.concatStringsSep "/" ([ basePath ] ++ pathSegments ++ [ repo.name ]);

  # ── flat ──────────────────────────────────────────────────────────────────
  #
  # Collapse everything to basePath / repo.name. Path segments are discarded.
  #
  # Example:
  #   basePath  = "$HOME/repos"
  #   repo.name = "ingest"
  # ⇒ "$HOME/repos/ingest"
  #
  # Warning: name collisions across nested groups will overwrite each other.
  #
  flat =
    {
      basePath,
      pathSegments,
      repo,
    }:
    "${basePath}/${repo.name}";

  # ── byService ─────────────────────────────────────────────────────────────
  #
  # Group by the `service` field on each repo (set by smart constructors).
  # Useful when you want all GitHub repos in one place and all Bitbucket
  # repos in another, regardless of how you organized them in the attrset.
  #
  # Example:
  #   repo.service = "github"
  #   repo.name    = "ingest"
  # ⇒ "$HOME/repos/github/ingest"
  #
  byService =
    {
      basePath,
      pathSegments,
      repo,
    }:
    let
      svc = repo.service or "unknown";
    in
    "${basePath}/${svc}/${repo.name}";

  # ── byOwner ───────────────────────────────────────────────────────────────
  #
  # Group by the `owner` field on each repo.
  #
  byOwner =
    {
      basePath,
      pathSegments,
      repo,
    }:
    let
      owner = repo.owner or "unknown";
    in
    "${basePath}/${owner}/${repo.name}";

  # ── byServiceOwner ────────────────────────────────────────────────────────
  #
  # Group by service then owner. Most common "browse mirror" layout.
  #
  # ⇒ "$HOME/repos/github/myorg/ingest"
  #
  byServiceOwner =
    {
      basePath,
      pathSegments,
      repo,
    }:
    let
      svc = repo.service or "unknown";
      owner = repo.owner or "unknown";
    in
    "${basePath}/${svc}/${owner}/${repo.name}";
}
