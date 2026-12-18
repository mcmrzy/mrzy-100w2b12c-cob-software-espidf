import 'package:flutter/material.dart';
import 'brand.dart';
import 'local_store.dart';
import 'ui_kit.dart';

const studioGold = Color(0xFFFFCC6A);
const studioInk = Color(0xFF191A1C);

/// Photographs are decorative. Actual output and connection state come from BLE.
class StudioPhoto extends StatelessWidget {
  const StudioPhoto({
    super.key,
    required this.asset,
    required this.child,
    this.dim = false,
  });
  final String asset;
  final Widget child;
  final bool dim;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(22),
    child: Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: studioInk,
            child: Opacity(
              opacity: dim ? .38 : 1,
              child: BrandIllustration(asset: asset),
            ),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Color(0xCC08090A),
                  Color(0x8008090A),
                  Color(0x0808090A),
                ],
                stops: [0, .42, .82],
              ),
            ),
          ),
        ),
        DefaultTextStyle.merge(
          style: const TextStyle(color: Colors.white),
          child: child,
        ),
      ],
    ),
  );
}

class FixtureTile extends StatelessWidget {
  const FixtureTile({
    super.key,
    required this.device,
    required this.live,
    required this.on,
    required this.ready,
    required this.summary,
    required this.colorLabel,
    required this.brightness,
    required this.swatch,
    required this.onTap,
    required this.onDetails,
  });
  final KnownDevice device;
  final bool live, on, ready;
  final String summary, colorLabel;
  final int? brightness;
  final Color? swatch;
  final VoidCallback? onTap;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final details = IconButton(
      tooltip: '设备详情',
      onPressed: onDetails,
      icon: Icon(
        Icons.info_outline_rounded,
        size: 21,
        color: live ? Colors.white : cx.textSub,
      ),
    );
    final name = Text(
      device.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: live ? Colors.white : cx.textMain,
        fontSize: live ? 21 : 16,
        fontWeight: FontWeight.w700,
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: InkWell(
        onTap: onTap,
        child: live
            ? StudioPhoto(
                asset: AppBrand.fixture,
                dim: !on || !ready,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.circle,
                            size: 7,
                            color: Color(0xFF88E6B0),
                          ),
                          const SizedBox(width: 7),
                          const Text(
                            '已连接',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFFE0E3DF),
                            ),
                          ),
                          if (device.role.isNotEmpty) ...[
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                '·  ${device.role}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.white70,
                                ),
                              ),
                            ),
                          ],
                          if (device.role.isEmpty) const Spacer(),
                          details,
                        ],
                      ),
                      FractionallySizedBox(widthFactor: .78, child: name),
                      const SizedBox(height: 16),
                      if (on && ready) ...[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              '$brightness',
                              style: numStyle(context, 43, color: Colors.white),
                            ),
                            Text(
                              ' %',
                              style: numStyle(context, 18, color: studioGold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Row(
                          children: [
                            Icon(
                              swatch == null
                                  ? Icons.thermostat_rounded
                                  : Icons.circle,
                              size: 16,
                              color: swatch ?? studioGold,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                colorLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ] else
                        Text(
                          ready ? summary : '输出未就绪',
                          style: const TextStyle(
                            color: studioGold,
                            fontSize: 16,
                          ),
                        ),
                      const SizedBox(height: 18),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            '调节灯光',
                            style: TextStyle(
                              fontSize: 13,
                              color: studioGold,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.arrow_forward_rounded,
                            size: 17,
                            color: studioGold,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              )
            : Padding(
                padding: const EdgeInsets.fromLTRB(14, 16, 6, 16),
                child: Row(
                  children: [
                    RoleLampIcon(role: device.role, size: 42),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          const SizedBox(height: 4),
                          Text(
                            summary,
                            style: TextStyle(color: cx.textSub, fontSize: 12),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              Text(
                                '未连接',
                                style: TextStyle(
                                  color: cx.textSub,
                                  fontSize: 12,
                                ),
                              ),
                              if (device.role.isNotEmpty)
                                Text(
                                  device.role,
                                  style: TextStyle(
                                    color: cx.textSub,
                                    fontSize: 12,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    details,
                  ],
                ),
              ),
      ),
    );
  }
}

class MeshShortcut extends StatelessWidget {
  const MeshShortcut({super.key, required this.onTap});
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return Material(
      color: cx.card,
      borderRadius: BorderRadius.circular(18),
      child: ListTile(
        onTap: onTap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(color: cx.infoBg, shape: BoxShape.circle),
          child: Icon(Icons.hub_outlined, color: cx.accent, size: 21),
        ),
        title: const Text(
          'Mesh 联控',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '多灯分组与同步控制',
          style: TextStyle(fontSize: 12, color: cx.textSub),
        ),
        trailing: Icon(Icons.chevron_right_rounded, color: cx.textSub),
      ),
    );
  }
}

class SceneCover extends StatelessWidget {
  const SceneCover({
    super.key,
    required this.scene,
    required this.onTap,
    this.preview = false,
    this.compact = false,
  });
  final Scene scene;
  final VoidCallback? onTap;
  final bool preview, compact;
  @override
  Widget build(BuildContext context) {
    final time = DateTime.fromMillisecondsSinceEpoch(scene.updatedAt);
    final cx = cobluxOf(context);
    if (compact) {
      return Material(
        color: cx.card,
        borderRadius: BorderRadius.circular(18),
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 9,
          ),
          leading: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  if (scene.entries.isEmpty) cx.infoBg,
                  for (final lamp in scene.entries.take(3))
                    if (!lamp.on)
                      const Color(0xFF74777A)
                    else
                      lamp.hsl?.swatch ??
                          Color.lerp(
                            const Color(0xFFFFB352),
                            const Color(0xFF8AC7FF),
                            ((lamp.cct - 2700) / 3800).clamp(0.0, 1.0),
                          )!,
                  const Color(0xFF292D30),
                ],
              ),
            ),
            child: const Icon(Icons.layers_outlined, color: Colors.white),
          ),
          title: Text(scene.name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${scene.entries.length} 盏灯  ·  ${time.month}/${time.day}${scene.note.isEmpty ? '' : '  ·  ${scene.note}'}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: onTap,
        ),
      );
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: StudioPhoto(
          asset: AppBrand.setPhoto,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.layers_outlined,
                      size: 16,
                      color: studioGold,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '${scene.entries.length} 盏灯${preview ? '' : '   ·   ${time.month}/${time.day}'}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Text(
                  scene.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                if (!preview && scene.note.isNotEmpty)
                  Text(
                    scene.note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70),
                  ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    const Text(
                      '预览方案',
                      style: TextStyle(
                        color: studioGold,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.arrow_forward_rounded,
                      size: 17,
                      color: studioGold,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
