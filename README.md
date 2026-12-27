# VR Vision for iPhone

Turns an iPhone in a cheap phone headset into see-through goggles: the 0.5x camera on both eyes, a window that stays in its place in the room, and buttons you press with your finger. On iPhones with a LiDAR a button is pushed like a real one, without it you point and wait for the ring.

This is the first test version. It checks:
- whether the 0.5x camera and the LiDAR work at the same time;
- how well the distance to the finger tip is measured;
- how straight a window lies on a wall.

Nothing is recorded and nothing is sent anywhere.

`build.sh` tests the maths and builds an unsigned `VRVision.ipa`; GitHub Actions runs it on every change and puts the result into Releases.