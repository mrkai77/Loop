//
//  DockSwipePayload.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//
// Ported from InstantSpaceSwitcher by jurplel, MIT License.
// https://github.com/jurplel/InstantSpaceSwitcher/blob/main/LICENSE
//

import CoreGraphics
import Foundation

enum DockSwipePayload {
    /// macOS 27 requires a packed IOHID queue element in the serialized CGEvent.
    static func augment(_ event: CGEvent, phase: Int64, sign: Double, velocity: Double) -> CGEvent? {
        guard var data = SkyLightToolBelt.eventData(for: event) else { return nil }
        guard data.prefix(4).elementsEqual([0, 0, 0, 2]) else { return nil }

        var payload = Data()
        func append(_ value: some FixedWidthInteger) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { payload.append(contentsOf: $0) }
        }

        // IOHIDSystemQueueElementHeader (28 bytes)
        append(event.timestamp == 0 ? mach_absolute_time() : event.timestamp)
        append(UInt64(0))
        append(UInt32(0))
        append(UInt32(0))
        append(UInt32(phase == 4 ? 2 : 1))

        // IOHIDFluidTouchGestureData (40 bytes)
        append(UInt32(40))
        append(UInt32(23))
        append(UInt32(phase) << 24)
        append(UInt32(0))
        append(Int32(0.1 * 65536))
        append(Int32(0))
        append(Int32(0))
        append(UInt32(0))
        append(UInt16(1))
        append(UInt16(3))
        append(Int32(sign))

        if phase == 4 {
            // IOHIDVelocityEventData (28 bytes)
            append(UInt32(28))
            append(UInt32(9))
            append(UInt32(0))
            append(UInt32(1))
            append(Int32(velocity * 65536))
            append(Int32(0))
            append(Int32(0))
        }

        data.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 255), 0x10, 0x6D])
        data.append(payload)
        return SkyLightToolBelt.event(from: data)
    }
}
