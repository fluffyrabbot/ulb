import Foundation
import LikeButtonCore
import LikeButtonHost

extension NativeMessagingHost {
    /// The host as a browser runs it from the application's own executable: reactions
    /// drawn as the person set them in the application, and each picture scaled to the
    /// size the browser draws it at.
    static func live() -> NativeMessagingHost {
        .live(
            symbolStyle: { Preferences().symbolStyle },
            picture: { ReactionArtwork.pictureData(from: $0, side: browserPictureSide) }
        )
    }
}
