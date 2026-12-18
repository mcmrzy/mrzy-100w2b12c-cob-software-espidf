import 'package:flutter/material.dart';

/// Display identity only. Package IDs, pairing links and stored keys stay stable.
abstract final class AppBrand {
  static const name = '妙耀 MEOWRE';
  static const wordmark = 'MEOWRE';
  static const lampName = '妙耀灯具';
  static const fixture = 'assets/brand/fixture.png';
  static const setPhoto = 'assets/brand/set.png';
  static const mark = 'assets/brand/mark.png';
  static const studio = 'assets/brand/studio.png';
  static const connect = 'assets/brand/connect.png';
  static const mascot = 'assets/brand/mascot.png';
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 30});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: const Color(0xFFFFCA61),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(
      Icons.camera_rounded,
      color: const Color(0xFF191A1B),
      size: size * .76,
    ),
  );
}

/// Editorial decoration, never used as evidence of a device model or state.
class BrandIllustration extends StatelessWidget {
  const BrandIllustration({super.key, required this.asset, this.height = 120});
  final String asset;
  final double height;

  @override
  Widget build(BuildContext context) => Image.asset(
    asset,
    height: height,
    width: asset == AppBrand.fixture || asset == AppBrand.setPhoto
        ? double.infinity
        : null,
    fit: asset == AppBrand.fixture || asset == AppBrand.setPhoto
        ? BoxFit.cover
        : BoxFit.contain,
    excludeFromSemantics: true,
    filterQuality: FilterQuality.medium,
  );
}
