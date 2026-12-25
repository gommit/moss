import Foundation
import SongKit
import StudioKit

// The remaining requirements are met by AudioEngine's own methods.
extension AudioEngine: AudioOutput {
    func useLanes(_ lanes: [Lane]) {
        setLanes(lanes.map { lane in
            // Mute is done by not scheduling the loop, so that his own playing is still heard.
            var lane = lane
            lane.isMuted = false
            return LaneSetup(lane)
        })
    }
}
