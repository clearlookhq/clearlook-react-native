package dev.clearlook

import androidx.navigation.NavController

/**
 * Screens from Jetpack Navigation (Compose or Fragments):
 *
 *   val nav = rememberNavController()
 *   LaunchedEffect(nav) { ClearlookNavigation.track(nav) }
 *
 * Each destination's route (or label) names the screen. Uses the app's own Navigation library;
 * Clearlook adds none.
 */
object ClearlookNavigation {
    @JvmStatic
    fun track(nav: NavController) {
        try {
            nav.addOnDestinationChangedListener { _, d, _ ->
                val name = d.route?.substringBefore('?')?.substringBefore("/{") ?: d.label?.toString()
                if (!name.isNullOrEmpty()) Clearlook.screen(name)
            }
        } catch (_: Throwable) {}
    }
}
