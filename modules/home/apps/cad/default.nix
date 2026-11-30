{
  config,
  lib,
  pkgs,
  ...
}:
{

  config = lib.mkIf (config.my.home.apps.enable && config.my.host.type == "workstation") {

    home.packages = with pkgs; [

      # 3D modelling (custom furniture for Sweet Home 3D)
      blender

      # Interior design
      (sweethome3d.overrideAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ makeWrapper ];
        # The nixpkgs launcher passes no -Xmx; set the heap explicitly so large
        # models with many textures/furniture don't hit the JVM's default ceiling.
        # Java2D's default XRender pipeline makes the 2D plan sluggish under
        # XWayland: every antialiased shape uploads a mask to the X server. The
        # OpenGL pipeline draws it on the GPU instead.
        postFixup = (old.postFixup or "") + ''
          wrapProgram $out/bin/sweethome3d --set JAVA_TOOL_OPTIONS "-Xmx8g -Dsun.java2d.opengl=true"
        '';
      }))

    ];

  };

}
