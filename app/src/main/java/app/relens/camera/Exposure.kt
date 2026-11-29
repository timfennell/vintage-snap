package app.relens.camera

import java.io.File

/** A frame on the roll: the camera's files and its own focus distance (dioptres). */
data class Exposure(val jpeg: File, val dng: File?, val cameraFocusD: Float?,
                    /** The lens's own raw focus reading in this frame's capture result (uncalibrated dioptres). */
                    val rawFocusD: Float? = null,
                    /** The burst merge, finishing in the background (the developer waits for it; the photographer doesn't). */
                    val merging: kotlinx.coroutines.Deferred<Unit>? = null)
