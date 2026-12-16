# Install options in detail

The details behind the choices `setup_rover.sh` offers. The short version is in the [README](../README.md#step-3-set-up-the-rover).

## Gamepad button/axis mapping

JetPack 6 (L4T R36.x) enumerates joystick axes and buttons differently from
JetPack 5 and from desktop Ubuntu, so the repo carries a `_jp6` variant of each
controller config. The installer detects JetPack 6 and defaults accordingly.

If your sticks and triggers come out swapped, re-run with the opposite choice:

```bash
./setup_rover.sh -r miti -g ps5 --jp6      # force the JetPack 6 map
./setup_rover.sh -r miti -g ps5 --no-jp6   # force the stock map
```

## ROS domain

`ROS_DOMAIN_ID` keeps one robot's ROS traffic apart from other robots on the same
network. Without it every robot uses domain 0, and one robot's controller can drive
another. Give each robot its own number from 0 to 101.

The installer writes it to `~/.bashrc`, `/etc/environment` and every service it
creates. If `~/.bashrc` already has one, that number is the default, so re-running
the installer keeps it. Leave the question empty for the ROS default (0).

## Cyclone DDS and losing the network

**The problem.** Out of the box, Cyclone DDS ties all ROS traffic to one network
port, normally the WiFi, even the messages between programs on the robot itself:
controller, input manager and driver. When the robot drives out of WiFi range,
that address disappears and every message stops. The controller seems to freeze
and the driver stops the robot, until the WiFi comes back. Logs show
`ddsi_udp_conn_write ... failed with retcode -1`.

**What the Cyclone option sets up to prevent it:**

- `/etc/cyclonedds/rover.xml`, which tells Cyclone to carry the robot's own traffic
  on **loopback** (`lo`), the computer's internal network. Loopback is always there,
  with or without a network, so the controller and the driver keep talking.
- The robot's **WiFi and Ethernet ports**, found automatically, listed in the same
  file as **optional**: used when they are connected, so a laptop on the network
  still sees the robot's topics, and never required, so the robot also starts
  with no network at all.
- `lo-multicast.service`, which switches on multicast for loopback at every boot.
  Linux leaves it off, and Cyclone needs it to find the other programs.
- `CYCLONEDDS_URI` pointing at that file in `~/.bashrc`, `/etc/environment` and
  every service.

Tested on ROS 2 Humble and Jazzy: with the WiFi switched off for 20 seconds, the
controller and odometry kept running without a gap.

One limit: if the robot software starts while no network is connected, laptops
cannot see the robot's topics until it is restarted
(`sudo systemctl restart roverrobotics`). Driving is not affected.

Re-run the installer after adding a network port, such as a USB WiFi adapter, so
it is added to the file.

## Zenoh (experimental)

Zenoh is a third middleware, offered with `--rmw zenoh` on **Jazzy only**. It is
**experimental here**: no robot in regular use runs it, and the notes below are the
reasons to be careful with it rather than cautions for their own sake.

**What the Zenoh option sets up:**

- `ros-<distro>-rmw-zenoh-cpp`, and `RMW_IMPLEMENTATION=rmw_zenoh_cpp` in
  `~/.bashrc`, `/etc/environment` and every service.
- `rover-zenohd.service`, a **router** on `127.0.0.1:7447`. Zenoh turns multicast
  discovery off by default, so without the router no ROS program finds another one.
  Every service is ordered after it, and each one waits up to 30 seconds for it.
- `/etc/zenoh/rover_router.json5` and `/etc/zenoh/rover_session.json5`, which keep
  the robot's own traffic on loopback. Zenoh does this out of the box, so there is
  no equivalent of `rover.xml` to write and **no `lo-multicast.service`**: it is
  plain TCP to `127.0.0.1`, not multicast.
- The address is written as `127.0.0.1`, not `localhost`, for two reasons: the
  stock router listens on IPv6 ANY and exits with
  `Address family not supported by protocol` on a computer with IPv6 switched off,
  and a name would make discovery depend on `/etc/hosts` resolving at boot.

**What it costs, and these are the reasons it is not the default:**

- **Another computer cannot see the robot's topics.** The router listens on
  loopback only (except with the 3D lidar, see below). Opening it to the network means `0.0.0.0:7447` with no
  authentication, which is a control port anyone on the same network can reach.
  The Cyclone option gets laptop visibility without that.
- **A Humble computer and a Jazzy computer cannot talk over Zenoh.** They discover
  each other and then every message is dropped, because the type hash is part of
  the key each side publishes under. There is no setting that fixes it.
- **One router per computer.** A second one cannot take port 7447 and exits, so do
  not start one by hand while the service is running.
- Upstream publishes Humble binaries but states it does not test them, which is
  why this installer offers Zenoh on Jazzy only.

**With the 3D lidar** the router listens on `tcp/0.0.0.0:7447` instead, as on the
RVC robots, so a laptop on WiFi links its own router to the robot and sees every
topic, the lidar's points too. The robot's own programs still connect over
`127.0.0.1`, so driving does not depend on WiFi. This opens the control port
described above to the robot's networks; keep the robot on a network you trust.
From the laptop (Jazzy, same `ROS_DOMAIN_ID`):

```bash
export RMW_IMPLEMENTATION=rmw_zenoh_cpp
ZENOH_CONFIG_OVERRIDE='connect/endpoints=["tcp/<robot-ip>:7447"]' ros2 run rmw_zenoh_cpp rmw_zenohd
```

Before putting Zenoh on a robot that reports to a cloud service, check that the
cloud agent can speak it too: the agent is a separate program with its own ROS
runtime, and if it only has Fast DDS then every check on the robot passes while
the cloud sees nothing.

## SICK multiScan 3D lidar

For a **SICK multiScan136** on Ethernet. The lidar has a fixed address
(`192.168.0.1` from the factory) and sends its points to this computer over UDP,
so the port it is plugged into needs an address on the same network. The installer:

- clones SICK's driver `sick_scan_xd` (branch `develop`) into the workspace and builds
  it with `-DROS_VERSION=2`, as on the RVC robots. Humble and Jazzy. The first build
  takes about 15 minutes on a Jetson.
- picks the lidar's port: the only free wired port, or the only one with a cable in,
  else it asks. A port that carries the internet route (the default route) is never
  offered. `--lidar-port` sets it.
- first shows what it sets up, the network service included, then asks only the last
  number of this computer's address (`192.168.0.___`, default 101). The first three numbers
  are the lidar's network, shared by both. `--lidar-pc-ip` and `--lidar-ip` set full
  addresses without questions.
- writes them to `/etc/default/rover-lidar-network` and installs
  `rover-lidar-network.service`, which runs `/usr/sbin/rover-lidar-network` at every
  boot, before the driver. The driver checks at start that this address exists.
- on Jazzy, sets `active: true`, `hostname` and `udp_receiver_ip` under `multiscan` in
  `accessories.yaml`, so the lidar starts with the driver (`/sick/points`, frame
  `sick_link`, about 20 Hz). The Humble driver has no `multiscan` entry: start it on
  its own with
  `ros2 launch sick_scan_xd sick_multiscan.launch.py hostname:=192.168.0.1 udp_receiver_ip:=192.168.0.101`.
- suggests Zenoh on Jazzy (Cyclone DDS on Humble). With Cyclone the lidar's port is left
  out of the interface list: the lidar speaks no ROS, and with its port in the list,
  laptops on WiFi stopped seeing the robot's topics on an RVC rover.

**How the service keeps WiFi working.** It only touches the lidar's port:

- static address, **no gateway and no DNS** on it, so the internet route and name
  lookups stay on WiFi (or the other Ethernet port)
- IPv6 off on it, and route metric 900 (NetworkManager uses 100 for Ethernet and 600
  for WiFi), so nothing else picks that port
- with NetworkManager it saves the connection `rover-lidar`, which also comes back by
  itself when the cable is plugged in again. Without NetworkManager it sets the
  address with `ip`.
- it warns when another port is already on the lidar's network (home WiFi is often
  `192.168.0.x`). The two would clash: change the lidar's address in SICK's web page
  or SOPAS, then re-run with `--lidar-ip` and `--lidar-pc-ip`.

Check it:

```bash
systemctl status rover-lidar-network    # the address, and whether the lidar answers
ip route                                # default route still on WiFi
sudo ping -c 3 192.168.0.1             # some Jetson images allow ping only with sudo
ros2 topic hz /sick/points              # Jazzy, once the driver runs
```

A lidar that is off or unplugged at boot is not an error: the service says so, and
the address comes when the link does.

## GPS (Jazzy only)

For a **u-blox ZED-F9P** receiver on USB, which appears as `/dev/ublox-gps`.
The installer:

- installs the driver package `ros-jazzy-ublox-gps` and holds its version, so an
  `apt upgrade` cannot change how it reads the settings
- creates `rover-ublox.service`, which runs the GPS separately from the driver: if
  the GPS drops out, the robot keeps driving

The settings and the on/off switch are in the `ublox_gps_node` block of
`roverrobotics_driver/config/accessories.yaml`, off by default. To switch it on, set
`active: true` there, then:

```bash
cd ~/rover_workspace && colcon build && sudo systemctl restart rover-ublox
ros2 topic hz /fix          # about 8 Hz
```

While it is off, `systemctl status rover-ublox` shows the service as skipped. That
is normal: it checks the switch once at each start and does nothing else.

**Add the GPS to your robot's model too.** None of the robot models include it by
default, and navigation needs to know where the antenna sits (frame `gps_link`). In
your robot's URDF in `roverrobotics_description/urdf/` (for example `miti.urdf`), add
`<xacro:include filename="$(find roverrobotics_description)/urdf/accessories/gps.urdf" />`
next to the other sensors, set the antenna position in `accessories/gps.urdf`, then
`colcon build` and `sudo systemctl restart roverrobotics`. See the GPS section of the
driver README (jazzy branch) for the full steps.

What the service does for you:

| Situation | What happens |
|---|---|
| Receiver enumerates late at boot | waits up to 30 s for `/dev/ublox-gps` |
| Receiver plugged in later | the GPS starts as soon as it appears |
| Receiver missing | waits 30 s for it, tries again 3 s later (so about every 33 s), and never gives up |
| Receiver hung | a USB power-cycle of the receiver before every start |
| Driver running but `/fix` silent | `gps-watchdog` restarts the GPS after two missed checks |
| No satellite fix (indoors) | nothing: not a fault a restart can cure |

Topics: `/fix`, `/fix_velocity` and `/navpvt`, in frame `gps_link`.

## Intel RealSense (optional)

How it installs depends on the computer:

| Platform | librealsense SDK | ROS wrapper |
|---|---|---|
| Intel/AMD x86, Raspberry Pi | prebuilt packages (`ros-$ROS_DISTRO-librealsense2`, falling back to Intel's apt repo), quick | `ros-$ROS_DISTRO-realsense2-camera` from apt |
| NVIDIA Jetson | built from source with CUDA when available; the longest step (see *Build speed* below) | `realsense-ros` built in your workspace |

Intel publishes no arm64 debs, which is why a Jetson has to build the SDK.

The source builds use fixed releases, not a moving branch: `LIBREALSENSE_VERSION` and
`REALSENSE_ROS_VERSION` at the top of `setup_rover.sh` (raise them together; realsense-ros
4.X.Y needs librealsense 2.X).

On the workspace path, `ros-$ROS_DISTRO-realsense2-camera-msgs` is also installed
from apt. A workspace build leaves the message libraries under
`install/realsense2_camera_msgs/`, and a client that loads typesupport only from
`/opt/ros/$ROS_DISTRO/lib` — a telemetry agent, for instance — cannot read them
there, so the camera's services and actions are invisible to it. The apt path
does not need this: `realsense2-camera` depends on the messages already.

**Unplug the camera before the Jetson SDK build.** The installer says so and
waits. Plug it back in afterwards.

**Build speed.** Intel's build script compiles two files at a time. The
installer raises that to one job per CPU core, capped at one job per 2 GB of
RAM so a small Jetson does not run out of memory, and never below two. It prints
the number it chose, for example `building with 14 parallel jobs (14 cores,
122 GB RAM)`:

| Jetson | Jobs |
|---|---|
| AGX Thor (14 cores, 128 GB) | 14 |
| AGX Orin 64 GB (12 cores) | 12 |
| AGX Orin 32 GB / Orin NX 16 GB (8 cores) | 8 / 7 |
| Orin Nano 8 GB (6 cores) | 3 |
| 4 GB modules, or memory unreadable | 2 (Intel's default) |

With Intel's two jobs the SDK build took about 14 minutes on an AGX Thor and
about 45 minutes on older Jetsons.

**JetPack and CUDA on a Jetson.** If you choose RealSense on a Jetson that has no
CUDA, the installer asks whether to install NVIDIA JetPack and CUDA first
(`nvidia-jetpack` from the L4T apt source, then `nvidia-cuda-dev` if `nvcc` is
still missing, and the CUDA paths in `~/.bashrc`). With CUDA the SDK processes
camera images on the GPU; without it the build still works, for the CPU only.
The question is not asked when CUDA is already installed or the computer is not
a Jetson. For unattended installs use `--with-jetpack`; `--no-jetpack` never
installs it.

**Start the camera at boot** runs `reset_realsense_usb.sh` before every start,
power-cycling the camera over USB, after waiting 20 s at boot for USB to
enumerate it: a camera that is missing when the node starts is otherwise never
picked up. `realsense-watchdog.timer` checks every 20 s that frames are
arriving and restarts the camera if they are not. The resets need a `NOPASSWD`
sudoers entry, written to `/etc/sudoers.d/rover-realsense` and scoped to that
one script.
