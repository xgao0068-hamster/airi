// natsume-out-probe: ask CoreAudio about the default output device in a separate process.
// Hammerspoon must not call hs.audiodevice.defaultOutputDevice() on its main thread at startup or on a device switch,
// because CoreAudio can block that call for a long time. This process can block instead, and the caller can kill it.
//
// Usage: natsume-out-probe
//   Writes one ASCII line to standard output and exits 0:  out <class> <named>
//   <class> is builtin, usb, bluetooth, airplay, other, or none (no default output device).
//   <named> is 1 when the device name looks like headphones, else 0. The name itself is never written.
//   Exit 4 when the self deadline passes.

import CoreAudio
import Foundation

// The deadline runs on a global queue and ends the process with _exit.
// The main thread can be the one that is blocked inside CoreAudio, so a main-queue timer would never fire.
// exit() could also wait on locks that the blocked thread holds.
DispatchQueue.global().asyncAfter(deadline: .now() + 6) { _exit(4) }

func headphonesByName(_ name: String) -> Bool {
    return name.contains("AirPods") || name.contains("耳机") || name.contains("Headphones")
}

var addr = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
var dev = AudioObjectID(0)
var size = UInt32(MemoryLayout<AudioObjectID>.size)
let found = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr && dev != 0
if !found {
    print("out none 0")
    fflush(stdout)
    exit(0)
}

addr.mSelector = kAudioDevicePropertyTransportType
var transport = UInt32(0)
size = UInt32(MemoryLayout<UInt32>.size)
var kind = "other"
if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr {
    switch transport {
    case kAudioDeviceTransportTypeBuiltIn: kind = "builtin"
    case kAudioDeviceTransportTypeUSB: kind = "usb"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: kind = "bluetooth"
    case kAudioDeviceTransportTypeAirPlay: kind = "airplay"
    default: kind = "other"
    }
}

addr.mSelector = kAudioObjectPropertyName
var name: CFString = "" as CFString
var nameSize = UInt32(MemoryLayout<CFString>.size)
let nameStatus = withUnsafeMutablePointer(to: &name) {
    AudioObjectGetPropertyData(dev, &addr, 0, nil, &nameSize, $0)
}
let named = nameStatus == noErr && headphonesByName(name as String)

print("out \(kind) \(named ? 1 : 0)")
fflush(stdout)
exit(0)
