# ── origins.nix ─────────────────────────────────────────────────────────────
#
#  Service-agnostic origin URL resolution.
#
#  Algebraic form:
#    OriginResolver = Spec → String       -- spec depends on the service
#    origins        = ServiceName → OriginResolver
#
#  This is an *open registry*: callers can extend it with their own service
#  resolvers (`origins // { mygit = { … }: …; }`) or bypass it entirely by
#  passing a raw URL string at the leaf.
#
#  Plain English: each function here turns the per-service specification
#  (owner+repo for GitHub, project+repo for Bitbucket, host+owner+repo for
#  self-hosted GitLab) into a clone URL. Use whichever you want at each
#  leaf — mixing services is free because each leaf carries its own spec.
#
{ lib }:
let
  # ── ssh-vs-https switch ────────────────────────────────────────────────────
  # Common helper for the `git@host:path` vs `https://host/path` choice.
  pickProtocol =
    { host, path, protocol }:
    if protocol == "ssh" then
      "git@${host}:${path}.git"
    else if protocol == "https" then
      "https://${host}/${path}.git"
    else
      throw "nix_git_clone.origins: unknown protocol '${protocol}', expected ssh|https";
in
{
  # ── github ────────────────────────────────────────────────────────────────
  #
  # Spec:  { owner : String, repo : String, protocol ? "ssh" } → String
  #
  github =
    {
      owner,
      repo,
      protocol ? "ssh",
    }:
    pickProtocol {
      host = "github.com";
      path = "${owner}/${repo}";
      inherit protocol;
    };

  # ── bitbucket ─────────────────────────────────────────────────────────────
  #
  # Spec:  { workspace : String, repo : String, protocol ? "ssh" } → String
  #
  # Note Bitbucket's "workspace" is its equivalent of GitHub's "owner".
  #
  bitbucket =
    {
      workspace,
      repo,
      protocol ? "ssh",
    }:
    pickProtocol {
      host = "bitbucket.org";
      path = "${workspace}/${repo}";
      inherit protocol;
    };

  # ── gitlab ────────────────────────────────────────────────────────────────
  #
  # Spec:  { owner : String, repo : String, host ? "gitlab.com", protocol ? "ssh" } → String
  #
  # `host` defaults to gitlab.com but supports self-hosted instances.
  # `owner` may itself be a slash-separated namespace (e.g. "group/subgroup").
  #
  gitlab =
    {
      owner,
      repo,
      host ? "gitlab.com",
      protocol ? "ssh",
    }:
    pickProtocol {
      inherit host;
      path = "${owner}/${repo}";
      inherit protocol;
    };

  # ── sourcehut ─────────────────────────────────────────────────────────────
  #
  # Spec:  { owner : String, repo : String, protocol ? "ssh" } → String
  #
  # sr.ht convention: owner names are prefixed with "~" in URLs.
  #
  sourcehut =
    {
      owner,
      repo,
      protocol ? "ssh",
    }:
    pickProtocol {
      host = "git.sr.ht";
      path = "~${owner}/${repo}";
      inherit protocol;
    };

  # ── codeberg ──────────────────────────────────────────────────────────────
  #
  # Spec:  { owner : String, repo : String, protocol ? "ssh" } → String
  #
  codeberg =
    {
      owner,
      repo,
      protocol ? "ssh",
    }:
    pickProtocol {
      host = "codeberg.org";
      path = "${owner}/${repo}";
      inherit protocol;
    };

  # ── raw ───────────────────────────────────────────────────────────────────
  #
  # Spec:  { url : String } → String
  #
  # The identity resolver — pass-through for arbitrary URLs.
  # Useful for self-hosted, weird, or non-standard origins.
  #
  raw = { url }: url;

  # ── mkCustom ──────────────────────────────────────────────────────────────
  #
  # Helper: builds an ssh/https-switching resolver for a generic host.
  # Use when you have a self-hosted forge that follows the standard
  # `<host>:<owner>/<repo>` layout.
  #
  # Spec:  { host : String } → ({ owner, repo, protocol ? "ssh" } → String)
  #
  mkCustom =
    { host }:
    {
      owner,
      repo,
      protocol ? "ssh",
    }:
    pickProtocol {
      inherit host;
      path = "${owner}/${repo}";
      inherit protocol;
    };
}
