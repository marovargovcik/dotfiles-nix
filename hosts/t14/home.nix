# The T14's part of the sway session (../../home/desktop.nix): its panel next
# to the Acer on the desk, the lid, the touchpad, and the bar's battery and
# backlight.
{ lib, ... }:
let
  laptop = "eDP-1";
  externals = [
    "DP-1"
    "DP-2"
    "DP-3"
    "DP-4"
    "HDMI-A-1"
  ];
in
{
  wayland.windowManager.sway.config = {
    output = {
      # Laptop sits left of the Acer with bottom edges level: 360 = 1440 - 1080.
      ${laptop} = {
        scale = "1";
        position = "0 360";
      };
      # Acer XV272U, matched by identifier so any port works. Sway takes the
      # fastest 1440p mode offered: 60Hz via USB-C->HDMI adapter, 144Hz via
      # USB-C->DP cable.
      "Acer Technologies XV272U 0x10508FFC" = {
        mode = "2560x1440@144Hz";
        position = "1920 0";
      };
    };

    # A plugged-in monitor becomes the main screen with workspaces 1-4 and the
    # laptop keeps only workspace 5. Without one, all five are on the laptop.
    # Closing the lid disables the panel, so 5 joins the rest on the external
    # and returns to the laptop when the lid opens.
    workspaceOutputAssign =
      map (ws: {
        workspace = ws;
        output = externals ++ [ laptop ];
      }) (map toString (lib.range 1 4))
      ++ [
        {
          workspace = "5";
          output = [ laptop ] ++ externals;
        }
      ];

    input."type:touchpad" = {
      natural_scroll = "enabled";
      # Press anywhere = left, two-finger press/tap = right, three = middle.
      click_method = "clickfinger";
      tap = "enabled";
      # Tap-then-touch would otherwise start a drag, selecting text under one finger.
      drag = "disabled";
      # PS/2 reports coarse, jumpy motion that acceleration would amplify.
      accel_profile = "flat";
      pointer_accel = "1";
      scroll_factor = "0.5";
    };

    # Lid closed without an external monitor still suspends (logind, ./default.nix).
    bindswitches =
      lib.mapAttrs
        (_: action: {
          inherit action;
          reload = true;
          locked = true;
        })
        {
          "lid:on" = "output ${laptop} disable";
          "lid:off" = "output ${laptop} enable";
        };

    # bindswitch only fires on change; cover starting sway with the lid shut.
    startup = lib.mkBefore [
      { command = "grep -q closed /proc/acpi/button/lid/LID/state && swaymsg output ${laptop} disable"; }
    ];
  };

  # Between the bar's network and keyboard-layout blocks (desktop.nix).
  programs.i3status-rust.bars.top.blocks = [
    {
      block = "battery";
      device = "BAT0";
      # Matches UPower's low and critical levels (./default.nix).
      warning = 15;
      critical = 5;
      format = " $icon $percentage ";
      full_format = " $icon $percentage ";
      empty_format = " $icon $percentage ";
      interval = 30;
    }
    # inotify on sysfs, no interval to set. Scroll changes brightness.
    {
      block = "backlight";
      device = "intel_backlight";
      format = " $icon $brightness ";
    }
  ];

  # Notifications go to the Acer, matched by connector name only (mako can't
  # match by identifier). If DP-3 isn't connected, they follow the focused
  # output.
  services.mako.settings.output = "DP-3";
}
