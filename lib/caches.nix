# Every binary cache the hosts and CI trust. Anyone can read them, no
# credentials. Hosts trust these keys as root, so whoever can push to one of
# these caches can poison every host.
# Plain data: modules/nix.nix reads it through specialArgs, and flake.nix
# checks CI's copy against it.
{
  kategory = {
    url = "https://kategory.cachix.org";
    key = "kategory.cachix.org-1:m12yTjotE5LqxSiBEAz4oSoHV6CwtpJm/dFOxf7yCVs=";
  };
  numtide = {
    url = "https://cache.numtide.com";
    key = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
  };
}
