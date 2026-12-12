{ config, pkgs, ... }:
let
  # Native Wayland build: the X11 one ran under XWayland in Plasma and lagged on
  # the N100. It still carries the X11 backend for the standalone Kodi session.
  #
  # Built against Python 3.12, not 26.05's 3.13 (2026-11-26): with 3.13, ~1 start in 3
  # segfaulted a second in, when the add-on services' interpreters all start at once
  # (core dumps: take_gil -> _PyThreadState_MustExit in CPythonInvoker::execute).
  # Kodi 21 is widely run on 3.12 (Ubuntu 24.04). Costs a local Kodi compile.
  kodiWayland = pkgs.kodi-wayland.override { python3Packages = pkgs.python312Packages; };
  kodiEnv = kodiWayland.withPackages (kodiPkgs: with kodiPkgs; [
    # 26.05 ships 0.9.1; 1.0 dropped the deprecated auth Jellyfin 12 rejects.
    # Drop this override once stable carries >= 1.0.
    (jellycon.overrideAttrs (old: {
      version = "1.0.2";
      src = old.src.override {
        rev = "v1.0.2";
        sha256 = "sha256-dpH611GZ+BG63bSFypcZ9VUtNCA/tL8zgKuaU7cCRII=";
      };
      # Music menu starts with Jellyfin's Playlists (normally a separate library).
      # Playlists and albums start with "Play all" / "Shuffle" rows; playlists play in order.
      # A series opens on "Next S06E04 - Title" (Jellyfin Next Up) and "Shuffle" rows.
      # If Kodi starts on a Forced subtitle track (signs/foreign lines only), switch to
      # the full track in the same language.
      # Those rows only play when pressed: the skin loading the focused row as a preview
      # (Showcase view) used to start the show as the remote moved across them.
      patches = (old.patches or [ ]) ++ [
        ./packages/jellycon-music-playlists.patch
        ./packages/jellycon-play-all.patch
        ./packages/jellycon-next-up.patch
        ./packages/jellycon-full-subtitles.patch
        ./packages/jellycon-series-open-guard.patch
      ];
    }))
    inputstream-adaptive
    inputstream-ffmpegdirect
    (callPackage ./packages/kodi-couchboard.nix { })
    # Music visualization: plain bars (projectM was too busy). Settings in
    # addon_data/visualization.spectrum: no rotation, slow.
    visualization-spectrum
    # Fireplace visualizer: Shadertoy renders a GLSL shader (optionally audio-reactive)
    # as the music visualization, i.e. full-screen while a playlist plays. Ships
    # packages/visualization.shadertoy fire preset; set as the active viz in
    # kodiSettingsGuard (musicplayer.visualisation). Swap the shader on the TV
    # (viz settings) if a different fire looks better.
    visualization-shadertoy
    # "Up next in 30 s" pop-up at the end of an episode; JellyCon hands it the next
    # episode (upnext_data) and plays it on the signal. JellyCon's own Yes/No prompt
    # is switched off in kodiSettingsGuard so the two don't compete.
    upnext
  ]);
  # Pins Kodi settings before it starts (2026-10-18). Kodi rewrites guisettings.xml on
  # exit, so the file can't be a home.file; instead every launch puts these back:
  #   audiooutput.config=1 (fixed 48 kHz): "best match" switched rate for each video,
  #     which hung pipewire-pulse for 20-30 s of silence and left playback ~8% fast
  #     and high-pitched for the rest of the session.
  #   filecache.memorysize=150 MB, readfactor=1000 (10x read-ahead): the 20 MB / 4x
  #     defaults are for low-RAM boxes; big Jellyfin files start and seek smoother.
  #   videoplayer.seekdelay=250 ms: the 750 ms default made every seek feel laggy;
  #     250 still lets repeated presses stack into one bigger jump.
  kodiSettingsGuard = pkgs.writeShellScript "kodi-settings-guard" ''
    G=$HOME/.kodi/userdata/guisettings.xml
    [ -f "$G" ] || exit 0
    ${pkgs.procps}/bin/pgrep -x kodi.bin >/dev/null && exit 0
    pin() {
      if ${pkgs.gnugrep}/bin/grep -q "<setting id=\"$1\"" "$G"; then
        ${pkgs.gnused}/bin/sed -i -E "s|<setting id=\"$1\"[^>]*>[^<]*</setting>|<setting id=\"$1\">$2</setting>|" "$G"
      else
        ${pkgs.gnused}/bin/sed -i "s|</settings>|    <setting id=\"$1\">$2</setting>\n</settings>|" "$G"
      fi
    }
    pin audiooutput.config 1
    pin audiooutput.samplerate 48000
    pin filecache.memorysize 150
    pin filecache.readfactor 1000
    pin videoplayer.seekdelay 250
    # Fireplace visualizer active while music plays (Shadertoy, not the spectrum bars).
    # Remove this pin to go back to the bars.
    pin musicplayer.visualisation visualization.shadertoy
    # JellyCon: send cast with list items, or the info screen has no people
    # (~0.2 s more per list, measured 2026-10-18)
    G=$HOME/.kodi/userdata/addon_data/plugin.video.jellycon/settings.xml
    [ -f "$G" ] && pin include_people true
    # ...and leave "play next episode" to Up Next (100 = JellyCon's prompt off)
    [ -f "$G" ] && pin promptPlayNextEpisodePercentage 100
  '';
  # Kodi's native PipeWire sink loses the HDMI output when the TV is switched on
  # (the sink is re-created) and every later stream fails with "could not create
  # stream" until Kodi restarts. Through pipewire-pulse the stream just follows the
  # new default sink.
  kodiWithPlugins = pkgs.symlinkJoin {
    name = "kodi-with-plugins";
    paths = [ kodiEnv ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      for b in kodi kodi-standalone; do
        [ -e $out/bin/$b ] && wrapProgram $out/bin/$b --set KODI_AE_SINK PULSE \
          --run ${kodiSettingsGuard}
      done
    '';
  };

  # Couch-remote launcher chords (keyd, see services.keyd below). keyd runs as root,
  # so each action is bounced into arcadia's graphical session with systemd-run --user.
  couchStart = pkgs.writeShellScript "couch-start" ''
    exec ${pkgs.systemd}/bin/systemd-run --user -M arcadia@.host --collect -q -- \
      ${pkgs.kdePackages.konsole}/bin/konsole -e game
  '';
  couchStop = pkgs.writeShellScript "couch-stop" ''
    exec ${pkgs.systemd}/bin/systemd-run --user -M arcadia@.host --collect -q -- \
      ${pkgs.bash}/bin/bash -c '${pkgs.procps}/bin/pkill -x moonlight; ${pkgs.openssh}/bin/ssh slava@192.168.1.42 /home/slava/Documents/projects/dotfiles/game-stream/stream-down.sh'
  '';
  couchKodi = pkgs.writeShellScript "couch-kodi" ''
    exec ${pkgs.systemd}/bin/systemd-run --user -M arcadia@.host --collect -q -- \
      ${kodiWithPlugins}/bin/kodi
  '';
  couchHeroic = pkgs.writeShellScript "couch-heroic" ''
    exec ${pkgs.systemd}/bin/systemd-run --user -M arcadia@.host --collect -q -- \
      ${pkgs.heroic}/bin/heroic
  '';
in
{
  imports = [
    ./hardware-configuration.nix
    ./jellyfin-transcode.nix
  ];

  # Bootloader
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.kernelParams = [ "consoleblank=0" ];
  boot.extraModprobeConfig = ''
    options r8169 aspm=0
  '';

  # Nix settings
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };
  nixpkgs.config.allowUnfree = true;

  # Networking
  networking.hostName = "arcadia";
  networking.networkmanager.enable = true;
  networking.firewall.enable = false;

  hardware.bluetooth.enable = true;
  services.blueman.enable = true;

  # Timezone & Locale
  time.timeZone = "America/Toronto";
  i18n.defaultLocale = "en_CA.UTF-8";

  # Intel Graphics
  hardware.graphics = {
    enable = true;
    # 32-bit Mesa (/run/opengl-driver-32) for 32-bit Windows games under Proton:
    # without it MM6 dies at startup with "failed to open iris ... i386-linux-gnu".
    enable32Bit = true;
    extraPackages = with pkgs; [
      intel-media-driver
      vpl-gpu-rt
      libvdpau-va-gl
    ];
  };
  hardware.cpu.intel.updateMicrocode = true;
  environment.sessionVariables.LIBVA_DRIVER_NAME = "iHD";

  # Display & Desktop
  services.xserver = {
    enable = true;
    desktopManager.kodi = {
      enable = true;
      package = kodiWithPlugins;
    };
  };

  services.desktopManager.plasma6.enable = true;

  services.displayManager.sddm = {
    enable = true;
    wayland.enable = true;
  };
  services.displayManager.autoLogin = {
    enable = true;
    user = "arcadia";
  };
  services.displayManager.defaultSession = "plasma";

  # Input
  services.libinput = {
    enable = true;
    mouse.naturalScrolling = true;
  };

  # Couch-remote launcher chords. The remote's keyboard has no Super key, so we use
  # Right Alt (AltGr — unused on en_CA) as a layer modifier: hold AltGr, then g/Shift+g/k/h.
  # keyd rewrites at the /dev/input layer, below the compositor, so it works in both
  # Plasma (Wayland) and the Kodi session. The couch-* scripts (see let block above)
  # bounce each action into arcadia's graphical session since keyd runs as root.
  services.keyd = {
    enable = true;
    keyboards.default = {
      ids = [ "*" ];
      settings = {
        main."rightalt" = "layer(launch)";
        launch = {
          "g" = "command(${couchStart})";   # AltGr+g → Konsole running `game`
          "k" = "command(${couchKodi})";    # AltGr+k → Kodi
          "h" = "command(${couchHeroic})";  # AltGr+h → Heroic (Epic/GOG/sideloaded games)
        };
        # AltGr+Shift+g → teardown. A composite layer is keyd's reliable way to make
        # the shifted chord distinct from plain AltGr+g (a same-layer S-g would not).
        "launch+shift"."g" = "command(${couchStop})";
      };
    };
  };

  # Audio (PipeWire)
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    jack.enable = true;
  };

  # Power - keep CPU efficient but NEVER sleep
  services.thermald.enable = true;
  powerManagement.enable = true;
  powerManagement.cpuFreqGovernor = "ondemand";

  # Disable ALL sleep/suspend (the nuclear option)
  systemd.targets.sleep.enable = false;
  systemd.targets.suspend.enable = false;
  systemd.targets.hibernate.enable = false;
  systemd.targets.hybrid-sleep.enable = false;

  services.logind = {
    settings.Login = {
      HandleSuspendKey = "ignore";
      HandleHibernateKey = "ignore";
      HandleLidSwitch = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      IdleAction = "ignore";
      IdleActionSec = 0;
    };
  };

  # Disable screen blanking/locking
  environment.etc."xdg/kscreenlockerrc".text = ''
    [Daemon]
    Autolock=false
    LockOnResume=false
  '';

  environment.etc."xdg/powermanagementprofilesrc".text = ''
    [AC][DPMSControl]
    idleTime=0
    [AC][DimDisplay]
    idleTime=0
    [AC][SuspendSession]
    idleTime=0
    suspendType=0
  '';

  # Auto-start Kodi
  environment.etc."xdg/autostart/kodi.desktop".text = ''
    [Desktop Entry]
    Type=Application
    Name=Kodi
    Exec=kodi
    X-KDE-autostart-phase=2
  '';

  # Allow input group to write to /dev/uinput (needed by antimicrox)
  services.udev.extraRules = ''
    KERNEL=="uinput", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"
  '';

  # Passwordless login
  security.pam.services.sddm.allowNullPassword = true;

  # Faster shutdown
  systemd.settings.Manager.DefaultTimeoutStopSec = "10s";

  # User
  users.users.arcadia = {
    isNormalUser = true;
    description = "Media Center";
    extraGroups = [ "networkmanager" "wheel" "video" "audio" "input" "render" "uinput" ];  # uinput: AntiMicroX virtual keyboard/mouse for controller-mapped games
  };

  # Packages
  environment.systemPackages = with pkgs; [
    wget
    git
    htop
    libva-utils
    intel-gpu-tools
    firefox
    brave
    libcec
    moonlight-qt
    heroic
    protonup-qt
    antimicrox
    mpv                 # low-latency doorbell viewer (couchboard addon)
    claude-code
    python3
  ];

  programs.nix-ld.enable = true;

  # GitHub Actions Runner
  services.github-runners.arcadia = {
    enable = true;
    url = "https://github.com/greenmushrooms/arcadia-nixos-config";
    tokenFile = "/home/arcadia/.github-runner-token";
    extraLabels = [ "nixos" ];
    user = "arcadia";
    serviceOverrides = {
      ReadWritePaths = [ "/home/arcadia/projects/arcadia-nixos-config" ];
      ProtectHome = false;
    };
  };

  # Dedicated rebuild service
  systemd.services.nixos-rebuild-switch = {
    description = "NixOS Rebuild Switch";
    # The switch runs from inside this unit. If its definition changed, the
    # switch would stop it (SIGTERM) and start a second copy that collides with
    # the still-running switch-to-configuration unit.
    restartIfChanged = false;
    stopIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStartPre = "-/run/current-system/sw/bin/systemctl reset-failed nixos-rebuild-switch-to-configuration.service";
      ExecStart = "/run/current-system/sw/bin/nixos-rebuild switch --refresh --no-write-lock-file --flake github:greenmushrooms/arcadia-nixos-config#arcadia";
    };
  };

  # Allow arcadia to trigger rebuild without password
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "nixos-rebuild-switch.service" &&
          subject.user == "arcadia") {
        return polkit.Result.YES;
      }
    });
  '';

  # Services
  services.openssh.enable = true;

  system.stateVersion = "25.11";
}
