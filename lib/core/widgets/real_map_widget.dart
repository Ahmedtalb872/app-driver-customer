import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import '../../models/models.dart';
import '../constants/colors.dart';
import '../services/map_tile_provider.dart';
import 'dart:async';

/// Renders the app's map with one of two engines, picked automatically by
/// platform: the real Google Maps SDK (`google_maps_flutter`) on Android/
/// iOS, or flutter_map (free OpenStreetMap tiles, or MapTiler - see
/// [MapTileProvider]) on web. Every call site uses the same constructor
/// params regardless of which engine ends up rendering - see
/// [_buildGoogleMap]/[_buildFlutterMap] for the platform-specific pieces
/// (marker icons in particular differ: native Google Maps markers can't
/// embed an arbitrary widget the way flutter_map's can).
class RealMapWidget extends StatefulWidget {
  final TripStatus? status;
  final bool showRoute;
  final bool animateCar;
  final double? pickupLat;
  final double? pickupLng;
  final double? destLat;
  final double? destLng;
  final double? carLat;
  final double? carLng;
  final List<LatLng>? routePolyline;

  /// Thick trail representing the driver's actual traveled path during an
  /// open trip (real GPS breadcrumbs, never a fabricated route).
  final List<LatLng>? tracePolyline;
  final Function(LatLng)? onMapTap;
  final bool interactive;

  /// Tile source for [FlutterMap] rendering only (web - see the class doc).
  /// Null (the default for every call site today) resolves to
  /// [defaultMapTileProvider] at build time - see [MapTileProvider] for how
  /// to swap providers later without touching call sites.
  final MapTileProvider? tileProvider;

  /// Whether the pickup marker can be dragged to fine-tune its position
  /// after an initial tap. Off by default so existing read-only map views
  /// (trip tracking, live operations, ...) are unaffected.
  final bool pickupDraggable;

  /// Whether the destination marker can be dragged. Off by default.
  final bool destDraggable;

  /// Called with the new coordinates while the pickup marker is being
  /// dragged. Only used when [pickupDraggable] is true.
  final ValueChanged<LatLng>? onPickupDragged;

  /// Called with the new coordinates while the destination marker is being
  /// dragged. Only used when [destDraggable] is true.
  final ValueChanged<LatLng>? onDestDragged;

  /// Fires continuously with the map's current center while the user pans
  /// it - drives a fixed-center "floating pin" overlay (drawn by the
  /// caller, not this widget - a real marker can't stay glued to the
  /// screen center while the map moves under it) instead of requiring a
  /// tap to place a marker. See [DestinationMapPickerScreen].
  final ValueChanged<LatLng>? onCameraMove;

  /// Hides Google's own default point-of-interest icons/labels (shops,
  /// pharmacies, schools, restaurants, ...) that are otherwise baked into
  /// its base map rendering - requested for the small "اضغط لاختيار الموقع
  /// من الخريطة" map preview on [DestinationSearchScreen], where they
  /// clutter a view that's only ever meant to show the current pickup
  /// point. Google Maps only (the [gmaps.GoogleMap] `style` property) -
  /// has no effect on the flutter_map/web path, whose raster tiles bake
  /// POIs into the tile images themselves. Off by default everywhere else.
  final bool hidePoiIcons;

  /// Shows the map's own floating zoom (+/-) and locate controls. On by
  /// default, matching every existing call site. Off for a small
  /// decorative/glanceable map (e.g. CustomerHomeScreen's header) where
  /// these would just be clutter crowding an already-small area, and
  /// [interactive] is false anyway so there's nothing to zoom or
  /// re-center.
  final bool showControls;

  /// Recolors the map's water features to this hex color (e.g. "#29B6F6")
  /// instead of Google's default blue - requested to match the brand's
  /// own accent blue (the car's headlight glow in the logo). Google Maps
  /// only, same caveat as [hidePoiIcons]. Null (the default) leaves
  /// Google's own water color untouched.
  final String? tintColorHex;

  const RealMapWidget({
    super.key,
    this.status,
    this.showRoute = false,
    this.animateCar = false,
    this.pickupLat,
    this.pickupLng,
    this.destLat,
    this.destLng,
    this.carLat,
    this.carLng,
    this.routePolyline,
    this.tracePolyline,
    this.onMapTap,
    this.interactive = true,
    this.tileProvider,
    this.pickupDraggable = false,
    this.destDraggable = false,
    this.onPickupDragged,
    this.onDestDragged,
    this.onCameraMove,
    this.hidePoiIcons = false,
    this.showControls = true,
    this.tintColorHex,
  });

  @override
  State<RealMapWidget> createState() => _RealMapWidgetState();
}

class _RealMapWidgetState extends State<RealMapWidget>
    with SingleTickerProviderStateMixin {
  // flutter_map (web only - see class doc).
  final MapController _mapController = MapController();
  final GlobalKey _mapAreaKey = GlobalKey();

  // Real Google Maps SDK (Android/iOS - see class doc). Only set once the
  // native map view has finished initializing, via GoogleMap's
  // onMapCreated callback in _buildGoogleMap().
  gmaps.GoogleMapController? _googleMapController;

  LatLng _currentCenter = const LatLng(18.0858, -15.9785); // Nouakchott center
  bool _isLoadingLocation = false;

  late AnimationController _carController;
  late Animation<double> _carAnimation;

  @override
  void initState() {
    super.initState();
    _determinePosition();

    _carController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 15),
    );

    _carAnimation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _carController, curve: Curves.easeInOut));

    if (widget.animateCar) {
      _carController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant RealMapWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animateCar != oldWidget.animateCar) {
      if (widget.animateCar) {
        _carController.repeat();
      } else {
        _carController.stop();
      }
    }

    // Auto-center map if new locations are provided
    if (widget.pickupLat != null && widget.pickupLng != null) {
      LatLng newLoc = LatLng(widget.pickupLat!, widget.pickupLng!);
      if (oldWidget.pickupLat != widget.pickupLat ||
          oldWidget.pickupLng != widget.pickupLng) {
        _moveCamera(newLoc, 14.0);
      }
    }

    // Same auto-center for the destination marker - e.g. selecting a
    // destination from the dispatch screen's autocomplete/registry picker
    // must pan the map, not just move the marker, exactly like pickup
    // already does above.
    if (widget.destLat != null && widget.destLng != null) {
      LatLng newDest = LatLng(widget.destLat!, widget.destLng!);
      if (oldWidget.destLat != widget.destLat ||
          oldWidget.destLng != widget.destLng) {
        _moveCamera(newDest, 14.0);
      }
    }
  }

  @override
  void dispose() {
    _carController.dispose();
    _googleMapController?.dispose();
    super.dispose();
  }

  /// True for a real web/Android/iOS build - the platforms
  /// `google_maps_flutter` actually supports, via `google_maps_flutter_web`
  /// on web specifically (see the class doc and web/index.html's Maps JS
  /// API script tag). Checking [defaultTargetPlatform] rather than just
  /// `!kIsWeb` matters for the non-web half of this: a plain `flutter test`
  /// run reports the host OS (e.g. `TargetPlatform.linux` on a GitHub
  /// Actions runner), not android/iOS, so tests and any future desktop
  /// target correctly keep using flutter_map instead of trying to stand up
  /// a native Google Maps platform view that isn't there. [kIsWeb] itself
  /// is reliably false in that same `flutter test` run (it's a real "am I
  /// compiled for web" constant, not host-OS-dependent), so it doesn't need
  /// the same guard.
  ///
  /// iOS uses Google Maps when a Maps key is built in. iOS additionally needs
  /// that key: the Google Maps SDK aborts the whole app when a map view is
  /// created without GMSServices.provideAPIKey (AppDelegate.swift only calls it
  /// when a key was built in). Without a key iOS falls back to flutter_map.
  /// iOS uses the GoogleMaps 10 build of the plugin (see pubspec.yaml).
  bool get _useGoogleMaps =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      (defaultTargetPlatform == TargetPlatform.iOS && _hasGoogleMapsKey);

  static bool get _hasGoogleMapsKey {
    try {
      return (dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '').trim().isNotEmpty;
    } catch (_) {
      // dotenv not loaded - treat as no key.
      return false;
    }
  }

  /// Pans/zooms whichever map engine is actually active - see [_useGoogleMaps]
  /// for how that's picked; both controllers need this same call from
  /// [didUpdateWidget]/[_determinePosition], which run regardless of engine.
  void _moveCamera(LatLng point, double zoom) {
    if (!_useGoogleMaps) {
      _mapController.move(point, zoom);
    } else {
      _googleMapController?.animateCamera(
        gmaps.CameraUpdate.newLatLngZoom(
          gmaps.LatLng(point.latitude, point.longitude),
          zoom,
        ),
      );
    }
  }

  void _zoomBy(double delta) {
    if (!_useGoogleMaps) {
      _mapController.move(
        _mapController.camera.center,
        _mapController.camera.zoom + delta,
      );
    } else if (delta > 0) {
      _googleMapController?.animateCamera(gmaps.CameraUpdate.zoomIn());
    } else {
      _googleMapController?.animateCamera(gmaps.CameraUpdate.zoomOut());
    }
  }

  Future<void> _determinePosition() async {
    if (!mounted) return;
    setState(() => _isLoadingLocation = true);
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) setState(() => _isLoadingLocation = false);
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          if (mounted) setState(() => _isLoadingLocation = false);
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        if (mounted) setState(() => _isLoadingLocation = false);
        return;
      }

      Position position = await Geolocator.getCurrentPosition();
      if (mounted) {
        setState(() {
          _currentCenter = LatLng(position.latitude, position.longitude);
          _isLoadingLocation = false;
        });
        _moveCamera(_currentCenter, 14.0);
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingLocation = false);
    }
  }

  /// Converts a global pointer position (as reported by a marker's drag
  /// gesture) into map coordinates, using the same conversion flutter_map's
  /// own tap handling uses internally (`MapCamera.offsetToCrs` on an offset
  /// relative to the map viewport's top-left corner). flutter_map (web)
  /// only - the Google Maps path uses each [gmaps.Marker]'s own
  /// `draggable`/`onDragEnd`, which needs no manual gesture handling.
  LatLng? _globalToLatLng(Offset globalPosition) {
    final box = _mapAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    final local = box.globalToLocal(globalPosition);
    return _mapController.camera.offsetToCrs(local);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        _useGoogleMaps ? _buildGoogleMap() : _buildFlutterMap(),

        // Map controls (Compass, location) - shared by both map engines.
        if (widget.showControls)
          Positioned(
            left: 16,
            bottom: 150, // Keep above bottom sheets
            child: Column(
              children: [
                _buildMapButton(Icons.add, () => _zoomBy(1)),
                const SizedBox(height: 8),
                _buildMapButton(Icons.remove, () => _zoomBy(-1)),
                const SizedBox(height: 8),
                _buildMapButton(
                  _isLoadingLocation ? Icons.hourglass_empty : Icons.my_location,
                  _determinePosition,
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// Web rendering: flutter_map with a swappable [MapTileProvider] (free
  /// OpenStreetMap tiles by default, or MapTiler - see
  /// `defaultMapTileProvider`). google_maps_flutter's web support is
  /// comparatively immature and this project's web build is a preview
  /// target rather than the distributed app, so web deliberately never
  /// touches the real Google Maps SDK.
  Widget _buildFlutterMap() {
    final tileProvider = widget.tileProvider ?? defaultMapTileProvider();

    // If no route provided but we have pickup/destination and want to show route
    List<LatLng> polylinePoints = widget.routePolyline ?? [];
    if (polylinePoints.isEmpty &&
        widget.showRoute &&
        widget.pickupLat != null &&
        widget.destLat != null) {
      polylinePoints = [
        LatLng(widget.pickupLat!, widget.pickupLng!),
        LatLng(widget.destLat!, widget.destLng!),
      ];
    }

    return FlutterMap(
      key: _mapAreaKey,
      mapController: _mapController,
      options: MapOptions(
        initialCenter: _currentCenter,
        initialZoom: 13.0,
        onTap: widget.interactive && widget.onMapTap != null
            ? (tapPosition, latLng) => widget.onMapTap!(latLng)
            : null,
        onPositionChanged: widget.onCameraMove != null
            ? (camera, hasGesture) {
                final center = camera.center;
                if (center != null) widget.onCameraMove!(center);
              }
            : null,
        interactionOptions: InteractionOptions(
          flags: widget.interactive ? InteractiveFlag.all : InteractiveFlag.none,
        ),
      ),
      children: [
        TileLayer(
          urlTemplate: tileProvider.urlTemplate,
          userAgentPackageName: tileProvider.userAgentPackageName,
        ),

        if (polylinePoints.isNotEmpty)
          PolylineLayer(
            polylines: [
              Polyline(
                points: polylinePoints,
                strokeWidth: 4.0,
                color: AppColors.primary,
              ),
            ],
          ),

        if (widget.tracePolyline != null && widget.tracePolyline!.length > 1)
          PolylineLayer(
            polylines: [
              Polyline(
                points: widget.tracePolyline!,
                strokeWidth: 6.0,
                color: AppColors.accent,
              ),
            ],
          ),

        MarkerLayer(markers: _buildMarkers()),

        SimpleAttributionWidget(source: Text(tileProvider.attribution)),
      ],
    );
  }

  /// Mobile rendering (Android/iOS): the real Google Maps SDK via
  /// `google_maps_flutter`. Requires a Maps SDK API key configured natively
  /// per platform (Android: `android/local.properties` → `MAPS_API_KEY`,
  /// already wired into `AndroidManifest.xml`; iOS:
  /// `GMSServices.provideAPIKey(...)` in `AppDelegate.swift`) - with no key
  /// configured, the map view still renders but tiles come back blank/grey,
  /// which is Google's own behavior, not a bug in this widget.
  Widget _buildGoogleMap() {
    List<LatLng> polylinePoints = widget.routePolyline ?? [];
    if (polylinePoints.isEmpty &&
        widget.showRoute &&
        widget.pickupLat != null &&
        widget.destLat != null) {
      polylinePoints = [
        LatLng(widget.pickupLat!, widget.pickupLng!),
        LatLng(widget.destLat!, widget.destLng!),
      ];
    }

    final polylines = <gmaps.Polyline>{};
    if (polylinePoints.isNotEmpty) {
      polylines.add(
        gmaps.Polyline(
          polylineId: const gmaps.PolylineId('route'),
          points: polylinePoints
              .map((p) => gmaps.LatLng(p.latitude, p.longitude))
              .toList(),
          width: 4,
          color: AppColors.primary,
        ),
      );
    }
    if (widget.tracePolyline != null && widget.tracePolyline!.length > 1) {
      polylines.add(
        gmaps.Polyline(
          polylineId: const gmaps.PolylineId('trace'),
          points: widget.tracePolyline!
              .map((p) => gmaps.LatLng(p.latitude, p.longitude))
              .toList(),
          width: 6,
          color: AppColors.accent,
        ),
      );
    }

    return gmaps.GoogleMap(
      // google_maps_flutter_web has a known limitation updating polylines
      // on an already-created map - markers update fine via the same
      // declarative polylines/markers props, but a polyline added after
      // creation (e.g. once the real route arrives asynchronously, well
      // after the map's first frame) silently never renders. Keying on
      // the actual polyline points forces Flutter to tear down and
      // recreate the whole platform view with the new polyline present
      // from creation, instead of relying on that broken in-place update.
      // The minor cost (camera resets to initialCameraPosition on that one
      // recreation) is far less disruptive than a route that never draws.
      // A ValueKey needs a value with real content equality - a List<LatLng>
      // compares by identity, which would be a NEW "different" key on
      // every single rebuild (forcing a full teardown/recreate each time,
      // not just when the route actually changes) rather than only when
      // the points themselves change. Joining into a string gives proper
      // value equality instead.
      key: ValueKey(
        polylinePoints.map((p) => '${p.latitude},${p.longitude}').join(';'),
      ),
      initialCameraPosition: gmaps.CameraPosition(
        target: gmaps.LatLng(_currentCenter.latitude, _currentCenter.longitude),
        zoom: 13.0,
      ),
      onMapCreated: (controller) => _googleMapController = controller,
      onTap: widget.interactive && widget.onMapTap != null
          ? (point) => widget.onMapTap!(LatLng(point.latitude, point.longitude))
          : null,
      onCameraMove: widget.onCameraMove != null
          ? (position) => widget.onCameraMove!(
              LatLng(position.target.latitude, position.target.longitude),
            )
          : null,
      zoomGesturesEnabled: widget.interactive,
      scrollGesturesEnabled: widget.interactive,
      rotateGesturesEnabled: widget.interactive,
      tiltGesturesEnabled: widget.interactive,
      // Web only: the default ("auto"/cooperative on a scrollable page) makes
      // one-finger drags scroll the page and needs two fingers to pan the
      // map, so an interactive map is made greedy to pan with one finger.
      webGestureHandling: widget.interactive
          ? gmaps.WebGestureHandling.greedy
          : null,
      zoomControlsEnabled: false, // Custom +/- buttons in build() instead.
      myLocationButtonEnabled: false, // Custom location button instead.
      style: _mapStyleJson,
      markers: _buildGoogleMarkers(),
      polylines: polylines,
    );
  }

  /// Combines [RealMapWidget.hidePoiIcons] and [RealMapWidget.tintColorHex]
  /// into the single style JSON array [gmaps.GoogleMap.style] takes - null
  /// (Google's own untouched default style) when neither is set.
  String? get _mapStyleJson {
    final rules = <String>[
      // iPhone: light grey map with white roads and dark-grey labels, the look
      // the customer asked for (Android keeps Google's default colours).
      if (defaultTargetPlatform == TargetPlatform.iOS) ...[
        '{"elementType": "geometry", "stylers": [{"color": "#f2f2f2"}]}',
        '{"featureType": "road", "elementType": "geometry", "stylers": [{"color": "#ffffff"}]}',
        '{"featureType": "road", "elementType": "geometry.stroke", "stylers": [{"color": "#e0e0e0"}]}',
        '{"elementType": "labels.text.fill", "stylers": [{"color": "#5f6368"}]}',
      ],
      if (widget.hidePoiIcons) ...[
        '{"featureType": "poi", "stylers": [{"visibility": "off"}]}',
        '{"featureType": "transit", "elementType": "labels.icon", "stylers": [{"visibility": "off"}]}',
      ],
      if (widget.tintColorHex != null)
        '{"featureType": "water", "stylers": [{"color": "${widget.tintColorHex}"}]}',
    ];
    if (rules.isEmpty) return null;
    return '[${rules.join(',')}]';
  }

  Widget _buildMapButton(IconData icon, VoidCallback onTap) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: Colors.black12, blurRadius: 4, offset: Offset(0, 2)),
        ],
      ),
      child: IconButton(
        icon: Icon(icon, color: AppColors.darkText, size: 20),
        onPressed: onTap,
      ),
    );
  }

  // -------------------------------------------------------------------
  // flutter_map (web) markers.
  // -------------------------------------------------------------------

  /// A location pin, optionally draggable. When [draggable], dragging the
  /// pin re-converts the pointer's position into map coordinates on every
  /// frame and reports it via [onDragged] - the parent screen owns the
  /// actual pickup/destination state and re-renders the marker at the new
  /// point, same as it does after a map tap.
  Widget _buildPinMarker({
    required Color color,
    required bool draggable,
    ValueChanged<LatLng>? onDragged,
  }) {
    final pin = Icon(Icons.location_pin, color: color, size: 36);
    if (!draggable || onDragged == null) return pin;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (details) {
        final latLng = _globalToLatLng(details.globalPosition);
        if (latLng != null) onDragged(latLng);
      },
      child: pin,
    );
  }

  List<Marker> _buildMarkers() {
    List<Marker> markers = [];

    if (widget.pickupLat != null && widget.pickupLng != null) {
      markers.add(
        Marker(
          point: LatLng(widget.pickupLat!, widget.pickupLng!),
          width: 40,
          height: 40,
          child: _buildPinMarker(
            color: AppColors.success,
            draggable: widget.pickupDraggable,
            onDragged: widget.onPickupDragged,
          ),
        ),
      );
    }

    if (widget.destLat != null && widget.destLng != null) {
      markers.add(
        Marker(
          point: LatLng(widget.destLat!, widget.destLng!),
          width: 40,
          height: 40,
          child: _buildPinMarker(
            color: AppColors.error,
            draggable: widget.destDraggable,
            onDragged: widget.onDestDragged,
          ),
        ),
      );
    }

    if (widget.carLat != null && widget.carLng != null) {
      markers.add(
        Marker(
          point: LatLng(widget.carLat!, widget.carLng!),
          width: 40,
          height: 40,
          child: _buildCarIcon(),
        ),
      );
    } else if (widget.showRoute &&
        widget.pickupLat != null &&
        widget.destLat != null) {
      // Animate a simulated car between pickup and destination
      markers.add(
        Marker(
          point: _getSimulatedCarLocation(),
          width: 40,
          height: 40,
          child: _buildCarIcon(),
        ),
      );
    }

    return markers;
  }

  Widget _buildCarIcon() {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: const BoxDecoration(
        color: AppColors.accent,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: Colors.black26, blurRadius: 6, offset: Offset(0, 2)),
        ],
      ),
      child: const Icon(
        Icons.local_taxi_rounded,
        color: AppColors.darkText,
        size: 16,
      ),
    );
  }

  // -------------------------------------------------------------------
  // Google Maps (Android/iOS) markers. Native markers can't embed an
  // arbitrary Flutter widget the way flutter_map's [Marker.child] does, so
  // these use the SDK's built-in colored pins instead of [_buildPinMarker]/
  // [_buildCarIcon] - same colors (green pickup, red destination), and a
  // simplified orange pin for the car instead of the custom taxi icon.
  // -------------------------------------------------------------------

  Set<gmaps.Marker> _buildGoogleMarkers() {
    final markers = <gmaps.Marker>{};

    if (widget.pickupLat != null && widget.pickupLng != null) {
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('pickup'),
          position: gmaps.LatLng(widget.pickupLat!, widget.pickupLng!),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(
            gmaps.BitmapDescriptor.hueGreen,
          ),
          draggable: widget.pickupDraggable,
          onDragEnd: widget.onPickupDragged == null
              ? null
              : (point) => widget.onPickupDragged!(
                  LatLng(point.latitude, point.longitude),
                ),
        ),
      );
    }

    if (widget.destLat != null && widget.destLng != null) {
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('destination'),
          position: gmaps.LatLng(widget.destLat!, widget.destLng!),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(
            gmaps.BitmapDescriptor.hueRed,
          ),
          draggable: widget.destDraggable,
          onDragEnd: widget.onDestDragged == null
              ? null
              : (point) => widget.onDestDragged!(
                  LatLng(point.latitude, point.longitude),
                ),
        ),
      );
    }

    if (widget.carLat != null && widget.carLng != null) {
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('car'),
          position: gmaps.LatLng(widget.carLat!, widget.carLng!),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(
            gmaps.BitmapDescriptor.hueOrange,
          ),
          anchor: const Offset(0.5, 0.5),
          flat: true,
        ),
      );
    } else if (widget.showRoute &&
        widget.pickupLat != null &&
        widget.destLat != null) {
      final simulated = _getSimulatedCarLocation();
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('car'),
          position: gmaps.LatLng(simulated.latitude, simulated.longitude),
          icon: gmaps.BitmapDescriptor.defaultMarkerWithHue(
            gmaps.BitmapDescriptor.hueOrange,
          ),
          anchor: const Offset(0.5, 0.5),
          flat: true,
        ),
      );
    }

    return markers;
  }

  LatLng _getSimulatedCarLocation() {
    if (widget.pickupLat == null || widget.destLat == null) {
      return _currentCenter;
    }

    double t = _carAnimation.value;

    if (widget.status == TripStatus.started) {
      // Move from pickup to destination
      double lat =
          widget.pickupLat! + (widget.destLat! - widget.pickupLat!) * t;
      double lng =
          widget.pickupLng! + (widget.destLng! - widget.pickupLng!) * t;
      return LatLng(lat, lng);
    } else if (widget.status == TripStatus.accepted ||
        widget.status == TripStatus.enRoute) {
      // Simulate coming to pickup
      double fakeStartLat = widget.pickupLat! - 0.01;
      double fakeStartLng = widget.pickupLng! - 0.01;
      double lat = fakeStartLat + (widget.pickupLat! - fakeStartLat) * t;
      double lng = fakeStartLng + (widget.pickupLng! - fakeStartLng) * t;
      return LatLng(lat, lng);
    }

    return LatLng(widget.pickupLat!, widget.pickupLng!);
  }
}

/// Circle-and-stem location marker (a filled circle floating above the
/// exact point, connected to it by a thin vertical line) instead of a
/// teardrop pin - the app's shared "this exact point" marker, used for a
/// fixed-center map picker's pin and similar small map previews. Shares
/// [AppColors.accent] (the app's brand blue) rather than hardcoding its
/// own color, so it follows that color everywhere it's used. The stem's
/// bottom tip, not the circle's center, is what marks the point - callers
/// typically offset this upward by half of [circleSize] + [stemLength] so
/// that tip lands exactly on the point they mean.
class MapPinMarker extends StatelessWidget {
  final double circleSize;
  final double stemLength;

  const MapPinMarker({super.key, this.circleSize = 16, this.stemLength = 16});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: circleSize,
          height: circleSize,
          decoration: BoxDecoration(
            color: AppColors.accent,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 3, offset: Offset(0, 1)),
            ],
          ),
        ),
        Container(width: 2, height: stemLength, color: AppColors.accent),
      ],
    );
  }
}
