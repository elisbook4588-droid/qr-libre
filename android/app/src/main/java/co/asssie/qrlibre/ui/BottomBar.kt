package co.asssie.qrlibre.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/**
 * Icon-only root navigation drawn as a floating pill: it keeps clear margin
 * from both sides and from the system navigation area, with a soft shadow and
 * a hairline border so it reads as a surface above the page rather than a band
 * glued to the screen edge.
 */
private val FloatingShape = RoundedCornerShape(30.dp)
@Composable
internal fun QrLibreBottomBar(
    selected: RootTab,
    onSelect: (RootTab) -> Unit,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 10.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(60.dp)
                .shadow(elevation = 4.dp, shape = FloatingShape, clip = false)
                .background(MaterialTheme.colorScheme.surface, FloatingShape)
                .border(1.dp, QrLibreColors.Divider, FloatingShape)
                .selectableGroup(),
            horizontalArrangement = Arrangement.spacedBy(54.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RootTab.entries.forEach { tab ->
                BottomBarItem(
                    tab = tab,
                    selected = tab == selected,
                    onClick = { onSelect(tab) },
                )
            }
        }
    }
}

/**
 * One icon-only tab. [selectable] supplies the tab role and the selected
 * semantics; the Spanish description is the only text TalkBack gets, because
 * the bar itself paints no labels.
 */
@Composable
private fun BottomBarItem(
    tab: RootTab,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val label = stringResource(tab.labelRes)
    // The selected tab gets a rounded lime wash, and the ripple is clipped to
    // the same shape so the press feedback is never a grey square.
    Box(
        modifier = Modifier
            .width(56.dp)
            .height(48.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(if (selected) QrLibreColors.LimeSoft else Color.Transparent)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painter = painterResource(tab.iconRes),
            contentDescription = null,
            tint = if (selected) QrLibreColors.BrandBlue else QrLibreColors.Muted,
            modifier = Modifier.size(27.dp),
        )
    }
}
