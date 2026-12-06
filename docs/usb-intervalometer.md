# USB intervalometer

The intervalometer can fire the shutter over the USB cable the app already
holds for Browse and Live Share, instead of Bluetooth. It is written for
Canon EOS, Nikon and generic PTP cameras. **None of it is verified on real
hardware yet**, not even on the EOS R; the assumptions below are what a
camera has to satisfy.

## Use

Connect the camera by cable, open the intervalometer and pick **Use the USB
camera**. It is not saved: it ends with the screen, and the paired
Bluetooth camera is back next time. It is offered only while the cable's
camera lists a remote capture operation.

| Camera | Photo plans | BULB plans | Video plans | Verified on hardware |
|---|---|---|---|---|
| Canon EOS with `RemoteReleaseOn`/`Off` | yes | yes | no | no |
| Canon EOS with only `BulbStart`/`End` | no | yes | no | no |
| Nikon, generic PTP | yes | no | no | no |

When a plan needs what the USB camera cannot do, Start stays off and the
screen says why; on a BULB-only Canon a photo plan reads *This camera only
offers BULB over USB. Choose a BULB plan.* Video plans work over the
Bluetooth remote.

## Cable drops and Disconnect

- **Unplugging or a dropped cable.** The run goes on and counts shots due
  meanwhile as missed. The app's connection supervisor reconnects when the
  camera is back; on Android that happens by itself only if Shutterlink may
  always open the camera (**Always open** ticked in Android's USB dialog).
  Otherwise the reconnect overlay asks for USB access first.
- **Disconnect.** While a USB time-lapse runs, the Disconnect buttons of
  the mode picker and Browse ask first: *A USB time-lapse is running.
  Disconnecting stops the camera link.* Disconnecting leaves the run going
  without a camera, so every further shot is missed.
- **An open BULB exposure on unplug or stop.** On stop, the run sends the
  closing command whatever the link shows, and only then shows the run as
  stopped. If that fails, the run says so and asks to check the camera;
  nothing tries again after a stop. After the last shot, a close the
  connected camera refuses is tried again every 3 s, 5 times; then the run
  ends and says the exposure may still be running. On Canon, closing the connection also
  releases a button still held. What a camera does with an exposure left
  open when the cable is pulled is **unverified**: it may keep exposing
  until the button is released over a new connection, or end by itself.

## Protocol operations

The camera's `GetDeviceInfo` operation list decides whether a camera has a
shutter at all; without a capture operation the camera is not offered.

- **Canon EOS:** `RemoteReleaseOn` (0x9128) and `RemoteReleaseOff` (0x9129)
  with parameter 3 (full press). A photo is a press and release. BULB holds
  the full press for the exposure. A press answered with `DeviceBusy`
  (0x2019) is tried again, three times 200 ms apart; a refused release is
  sent once more after a short wait. When a press or a release fails and
  the button may still be held, the run treats it like an open exposure:
  it sends the release again at the next shot, at the end of the run and
  on stop, and warns while it has not been taken.
- **Canon EOS, BULB fallback:** only bodies that list `BulbStart` (0x9125)
  and `BulbEnd` (0x9126) but not `RemoteReleaseOn`/`Off` use those, with no
  parameters, and for BULB only. Photo plans cannot start on such a body.
- **Nikon and generic PTP:** standard `InitiateCapture` (0x100E) with
  parameters 0, 0 (default storage and format), retried briefly on
  `DeviceBusy` (0x2019). No BULB.

The command completes when the camera accepted it, not when the exposure
ended; the run times BULB exposures itself.

## Assumptions

Ranked by how likely a real camera is to break them. All are unverified.

1. A Canon EOS R accepts 0x9128/0x9129 with parameter 1 = 3 for a photo, and
   when held, for BULB. The camera must be on BULB for BULB plans.
2. Canon bodies that list only `BulbStart`/`BulbEnd` time BULB with them,
   without parameters.
3. Nikon bodies accept `InitiateCapture` with 0, 0. Z bodies may need vendor
   operations, which are not used.
4. Nikon may keep a shot taken with `InitiateCapture` in its SDRAM instead
   of writing it to the card, unless the recording media property
   (0xD10B) is set to the card. Shutterlink does not set it.
5. BULB over Nikon and generic PTP is unsupported. It is reported, not
   attempted.
6. The USB session can stay open next to Browse and Live Share, which share
   the one client.
7. A release sent on a new connection, with no press of its own, does no
   harm; its refusal is ignored.

## In the code

`UsbShutterRemote` (`lib/remote/usb_shutter_remote.dart`) implements the
same `ShutterRemote` as the Bluetooth remote. It follows a `UsbCameraSource`,
which the app backs with the connection cubit, yielding the client only for
a USB connection. `IntervalometerCubit.useUsb()` attaches it.
