# The agent account may reach the internet - it has to test what it builds -
# but nothing private. The rules live in programs/software-factory, where
# checks.shell-tests validates them with nft.
{
  config,
  root,
  inputs,
  pkgs,
  ...
}:
let
  factory = import "${root}/adapters/software-factory.nix" { inherit inputs pkgs; };
in
{
  networking.nftables = {
    enable = true;
    tables.factory-egress = {
      family = "inet";
      content = factory.mkEgressRules config.users.users.${config.myConfig.user.name}.uid;
    };
  };
}
