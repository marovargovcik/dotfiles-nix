{ pkgs, ... }:

let
  gateway = pkgs.callPackage ../../pkgs/deepseek-gateway { };
in
{
  systemd.services.deepseek-gateway = {
    description = "Loopback DeepSeek gateway";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = "/etc/credstore.encrypted/deepseek";
    serviceConfig = {
      ExecStart = "${gateway}/bin/deepseek-gateway";
      LoadCredentialEncrypted = "deepseek";
      DynamicUser = true;
      User = "deepseek-gateway";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      LimitCORE = 0;
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
