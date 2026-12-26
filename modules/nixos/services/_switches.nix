let
  operations = builtins.fromJSON (builtins.readFile ../homelab/dashboard/switches.json);
in
{
  inherit operations;
  units = builtins.mapAttrs (_: op: op.unit) operations;
  services = map (op: "${op.unit}.service") (builtins.attrValues operations);
}
