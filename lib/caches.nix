# Every binary cache the hosts and CI trust, grouped by who can read it.
# Plain data: modules/nix.nix reads it through specialArgs, and flake.nix
# checks CI's copy against it.
{
  # Anyone can read these, no credentials.
  public = {
    numtide = {
      url = "https://cache.numtide.com";
      key = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
    };
  };

  # Cachix private caches: a read needs a token, which hosts get from the
  # `cachix-netrc` secret.
  private = {
    nixos-personal = {
      url = "https://nixos-personal.cachix.org";
      key = "nixos-personal.cachix.org-1:FYC7imiB1l/oJEZJSVAi7ZzIokb0kYTN8OxZX44QOpw=";
    };
    kategory = {
      url = "https://kategory.cachix.org";
      key = "kategory.cachix.org-1:m12yTjotE5LqxSiBEAz4oSoHV6CwtpJm/dFOxf7yCVs=";
    };
  };
}
