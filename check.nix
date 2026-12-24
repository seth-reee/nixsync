{
  imports = [ ./default.nix ];
  services.nixos-sync = {
    enable = true;
    repository = "https://git.example.org/admin/nixos-config.git";
  };
  system.stateVersion = "25.11";
}
