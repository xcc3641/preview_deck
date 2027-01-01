/// A screen the app can be shown on, in logical pixels.
class Device {
  const Device(
    this.id,
    this.name,
    this.w,
    this.h, {
    this.safe = const [0, 0, 0, 0],
    this.turnedSafe,
    this.radius = const [0, 0, 0, 0],
    this.bezel = 12,
    this.camera,
    this.group,
    this.crease = false,
  });

  final String id, name;
  final double w, h;

  /// Top, right, bottom, left.
  final List<double> safe;

  /// Safe area after turning the device. Null: it is only used one way.
  final List<double>? turnedSafe;

  /// Screen corners: top left, top right, bottom right, bottom left.
  final List<double> radius;
  final double bezel;

  /// Left, top, width, height of the camera cutout.
  final List<double>? camera;

  /// Poses of one foldable share a group and one button.
  final String? group;

  /// Folded halfway: only the crease is drawn, the app is not told.
  final bool crease;

  Screen screen({bool turned = false}) => turned && turnedSafe != null
      ? Screen('$id-turned', this, h, w, turnedSafe!)
      : Screen(id, this, w, h, safe);

  /// The layouts worth a picture. Half folded looks like unfolded.
  List<Screen> get screens => crease ? const [] : [screen(), if (turnedSafe != null) screen(turned: true)];

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'group': group ?? id,
    'radius': radius,
    'bezel': bezel,
    'camera': camera,
    'crease': crease,
    'screen': screen().toJson(),
    if (turnedSafe != null) 'turned': screen(turned: true).toJson(),
  };
}

/// A device in one orientation.
class Screen {
  const Screen(this.id, this.device, this.w, this.h, this.safe);
  final String id;
  final Device device;
  final double w, h;
  final List<double> safe;

  Map<String, Object> toJson() => {'id': id, 'w': w, 'h': h, 'safe': safe};
}

/// Sizes come from Apple's device data, safe areas were checked against the
/// presets of device_preview. The foldable's were measured in the simulator.
const builtIn = [
  Device(
    'iphone',
    'iPhone',
    402,
    874,
    safe: [62, 0, 34, 0],
    radius: [55, 55, 55, 55],
    bezel: 11,
    camera: [139, 14, 124, 36],
  ),
  Device('iphone-se', 'iPhone SE', 375, 667, safe: [20, 0, 0, 0], radius: [6, 6, 6, 6]),
  Device(
    'ipad',
    'iPad',
    834,
    1210,
    safe: [32, 0, 25, 0],
    turnedSafe: [32, 0, 25, 0],
    radius: [30, 30, 30, 30],
    bezel: 24,
  ),
  Device(
    'duo-closed',
    'Duo closed',
    466,
    678,
    safe: [0, 84, 20, 0],
    radius: [8, 59, 59, 8],
    camera: [406, 24, 34, 34],
    group: 'duo',
  ),
  Device(
    'duo-half',
    'Duo half',
    951,
    669,
    safe: [0, 84, 20, 0],
    turnedSafe: [54, 0, 20, 0],
    radius: [55, 55, 55, 55],
    bezel: 13,
    group: 'duo',
    crease: true,
  ),
  Device(
    'duo-open',
    'Duo open',
    951,
    669,
    safe: [0, 84, 20, 0],
    turnedSafe: [54, 0, 20, 0],
    radius: [55, 55, 55, 55],
    bezel: 13,
    group: 'duo',
  ),
];
