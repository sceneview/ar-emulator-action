package io.github.sceneview.aremulator.testapp

import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import com.google.ar.core.Anchor
import com.google.ar.core.Plane
import com.google.ar.core.TrackingState
import io.github.sceneview.ar.ARSceneView
import io.github.sceneview.ar.arcore.createAnchorOrNull
import io.github.sceneview.ar.arcore.getUpdatedPlanes
import io.github.sceneview.math.Position
import io.github.sceneview.math.Size
import io.github.sceneview.rememberEngine
import io.github.sceneview.rememberMaterialLoader
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * Minimal ARCore app used by `.github/workflows/self-test.yml` to verify
 * `sceneview/ar-emulator-action` end to end on GitHub-hosted CI.
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            TestARScene()
        }
    }
}

@Composable
private fun TestARScene() {
    val engine = rememberEngine()
    val materialLoader = rememberMaterialLoader(engine)
    val cubeMaterial = remember(materialLoader) {
        materialLoader.createColorInstance(
            color = Color(0xFF1E88E5),
            metallic = 0.1f,
            roughness = 0.4f,
        )
    }

    var anchor by remember { mutableStateOf<Anchor?>(null) }
    val frameCount = remember { AtomicInteger(0) }
    val lastLogMs = remember { AtomicLong(0L) }

    ARSceneView(
        modifier = Modifier.fillMaxSize(),
        engine = engine,
        materialLoader = materialLoader,
        planeRenderer = true,
        onSessionUpdated = { session, frame ->
            val frames = frameCount.incrementAndGet()
            val planes = session.getAllTrackables(Plane::class.java)
                .count { it.trackingState == TrackingState.TRACKING }

            if (anchor == null) {
                anchor = frame.getUpdatedPlanes()
                    .firstOrNull {
                        it.type == Plane.Type.HORIZONTAL_UPWARD_FACING &&
                            it.trackingState == TrackingState.TRACKING
                    }
                    ?.let { plane -> plane.createAnchorOrNull(plane.centerPose) }
            }

            val now = SystemClock.elapsedRealtime()
            val prev = lastLogMs.get()
            if (now - prev >= 1_000L && lastLogMs.compareAndSet(prev, now)) {
                Log.i(
                    TAG,
                    "frames=$frames state=${frame.camera.trackingState} planes=$planes anchors=${if (anchor != null) 1 else 0}",
                )
            }
        },
    ) {
        anchor?.let { placedAnchor ->
            AnchorNode(anchor = placedAnchor) {
                CubeNode(
                    size = Size(0.25f),
                    position = Position(0f, 0.125f, 0f),
                    materialInstance = cubeMaterial,
                )
            }
        }
    }
}

private const val TAG = "ARTracking"
