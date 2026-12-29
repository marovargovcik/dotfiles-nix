{ buildGoModule }:

buildGoModule {
  pname = "deepseek-gateway";
  version = "1";
  src = ./.;
  vendorHash = null;
  env.CGO_ENABLED = 0;
}
