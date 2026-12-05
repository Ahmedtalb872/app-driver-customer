import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../../core/constants/colors.dart';
import '../../core/services/geocoding_service.dart';
import '../../core/services/ride_repository.dart';
import '../../core/widgets/real_map_widget.dart';
import '../destinations/data/repositories/destination_search_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/models.dart';
import '../../providers/app_state_provider.dart';
import '../profile/profile_screen.dart';
import '../trips/delivery_locations_screen.dart';
import '../trips/my_trips_screen.dart';
import '../trips/trip_planner_screen.dart';
import '../trips/trip_tracking_screen.dart';
import '../wallet/wallet_screen.dart';

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});

  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  String? _pushedActiveTripId;

  final _destinationSearchRepository = DestinationSearchRepository();

  double? _pickupLat;
  double? _pickupLng;
  String? _pickupAddress;
  bool _isLocating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _determinePickup();
    _resumeActiveTripIfAny();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pickupAddress ??= AppLocalizations.of(context)!.myCurrentLocation;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Nothing else in this app ever reacts to app-lifecycle transitions -
  /// this screen is the sole exception, specifically so a still-active trip
  /// isn't missed on the far more common case of the app being backgrounded
  /// and later resumed *without* the process actually restarting (a full
  /// restart already re-triggers [_resumeActiveTripIfAny] via [initState],
  /// but that alone left a gap: the OS can resume this exact same
  /// long-lived screen instance - initState never runs again - after the
  /// customer switched away mid-request and the trip only became active
  /// while they were gone).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumeActiveTripIfAny();
    }
  }

  /// Best-effort: [AppStateProvider.activeTrip] only ever lives in memory -
  /// this app has no local persistence of it at all - so if this customer
  /// already has a trip running server-side that this screen doesn't know
  /// about yet (the app was restarted after losing connectivity mid-trip,
  /// simply relaunched, or just resumed from the background - see
  /// [didChangeAppLifecycleState]), there would otherwise be no way back
  /// into [TripTrackingScreen] even though the trip is still very much
  /// active. build() below already pushes it whenever provider.activeTrip
  /// holds a non-terminal trip; this just makes sure that field actually
  /// gets populated here too, not only by [TripTrackingScreen] itself once
  /// already open.
  Future<void> _resumeActiveTripIfAny() async {
    if (!mounted) return;
    final provider = context.read<AppStateProvider>();
    if (provider.activeTrip != null) return;
    try {
      final trip = await RideRepository.instance.fetchActiveTrip();
      if (trip != null && mounted) {
        provider.setActiveTripFromBackend(trip);
      }
    } catch (e) {
      // Best effort - a fetch failure just leaves the customer on the home
      // screen, same as if they truly had no active trip. debugPrint alone
      // is invisible on a real installed APK (only shows with a debugger
      // attached), and a reported case of this exact failure mode (a still-
      // open trip not being resumed after a full app close/reopen) had no
      // way to be diagnosed without it - a visible SnackBar at least lets
      // whoever hits this screenshot the real error.
      debugPrint('CustomerHomeScreen: fetchActiveTrip failed: $e');
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                AppLocalizations.of(context)!.checkActiveTripError('$e'),
              ),
              duration: const Duration(seconds: 8),
            ),
          );
        });
      }
    }
  }

  Future<void> _determinePickup() async {
    setState(() => _isLocating = true);
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      final position = await Geolocator.getCurrentPosition();
      if (!mounted) return;
      setState(() {
        _pickupLat = position.latitude;
        _pickupLng = position.longitude;
      });

      // A short "بالقرب من <known place>" label reads far better here than
      // Nominatim's raw multi-part address (street/neighborhood/district/
      // country all joined with commas) - only falls back to that raw
      // address when nothing is registered nearby. This is also what
      // TripPlannerScreen pre-fills its pickup field with, so fixing it
      // here fixes both places at once.
      final address =
          await _destinationSearchRepository.nearbyLabel(
            position.latitude,
            position.longitude,
          ) ??
          await GeocodingService.instance.reverseGeocode(
            position.latitude,
            position.longitude,
          );
      if (mounted && address != null) {
        setState(() => _pickupAddress = address);
      }
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  /// Opens [TripPlannerScreen], which owns the pickup/destination pickers
  /// and the normal-vs-open choice for both - pre-filled with the
  /// GPS-detected pickup point above, freely changeable there.
  void _openTripPlanner() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => TripPlannerScreen(
          initialPickupLat: _pickupLat,
          initialPickupLng: _pickupLng,
          initialPickupAddress:
              _pickupAddress ?? AppLocalizations.of(context)!.myCurrentLocation,
        ),
      ),
    );
  }

  /// Parcel delivery entry point, separate from [TripPlannerScreen] (a
  /// delivery isn't a "trip type" - it always has a destination and
  /// collects a recipient/package instead of a passenger count, see
  /// DeliveryRequestScreen). Opens [DeliveryLocationsScreen], which asks
  /// for BOTH the pickup (where the package is collected from) and the
  /// destination inline on one screen - the same LocationSearchField
  /// type-to-search-or-pick-from-map pattern the normal ride's
  /// pickup/destination fields use - rather than silently locking pickup to
  /// the customer's detected GPS location with no way to change it, which is
  /// wrong whenever the parcel isn't actually being picked up from wherever
  /// the customer is standing.
  void _startDeliveryRequest() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => DeliveryLocationsScreen(
          initialPickupLat: _pickupLat,
          initialPickupLng: _pickupLng,
          initialPickupAddress: _pickupAddress,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppStateProvider>(context);

    final screens = [
      _buildDashboardView(),
      const MyTripsScreen(showAppBar: false),
      const WalletScreen(showAppBar: false),
      const ProfileScreen(showAppBar: false),
    ];

    final activeTrip = provider.activeTrip;
    final tripInProgress =
        activeTrip != null &&
        (activeTrip.status == TripStatus.searching ||
            activeTrip.status == TripStatus.accepted ||
            activeTrip.status == TripStatus.enRoute ||
            activeTrip.status == TripStatus.arrived ||
            activeTrip.status == TripStatus.started);

    if (tripInProgress && _pushedActiveTripId != activeTrip.id) {
      _pushedActiveTripId = activeTrip.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => TripTrackingScreen(tripId: activeTrip.id),
          ),
        );
      });
    } else if (!tripInProgress) {
      _pushedActiveTripId = null;
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      bottomNavigationBar: _buildBottomNavigationBar(),
      // Requested: a plain cut between tabs read as the app "jumping" -
      // fades/slides the new tab in instead of swapping instantly. Keyed on
      // the tab index so AnimatedSwitcher treats each tab as a distinct
      // widget (otherwise two StatelessWidget subtrees of the same runtime
      // type - e.g. switching away and back to MyTripsScreen - would be
      // treated as "the same widget, just rebuilt" and never animate).
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.02),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: KeyedSubtree(
          key: ValueKey(_currentIndex),
          child: screens[_currentIndex],
        ),
      ),
    );
  }

  /// Requested: "اريد الخريطة ان تملئ جميع خلفية التطبيق في الواجهة
  /// الرئيسية" - the live map now fills the entire dashboard as a fixed
  /// backdrop (centered on the detected pickup point, same as every other
  /// map in the app), not just a header strip - the logo/locate row, the
  /// "موقعك الحالي" card, and the service cards all float and scroll over
  /// it instead. Non-interactive (a glance, not something to pan/zoom from
  /// here) with its own +/- and locate controls hidden - the locate button
  /// in the row below already covers that action.
  Widget _buildDashboardView() {
    // LayoutBuilder instead of plain StackFit.expand: on web,
    // google_maps_flutter_web's underlying HtmlElementView only ever sized
    // itself to this screen's old fixed 300px header - a size this Stack
    // communicates through percentage/flex constraints alone didn't reach
    // it. Measuring the real available size here and handing the map an
    // explicit SizedBox of exactly that size (recreated via the ValueKey
    // whenever it changes, e.g. a browser resize) gives the platform view
    // a concrete pixel size to actually size its <div> to.
    return LayoutBuilder(
      builder: (context, constraints) {
        final mapSize = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          fit: StackFit.expand,
          children: [
            // Requested: no map on the home screen on iPhone - a plain white
            // background instead. The map stays on the other search screens,
            // where iOS uses flutter_map.
            if (defaultTargetPlatform == TargetPlatform.iOS)
              const ColoredBox(color: Colors.white),
            if (defaultTargetPlatform != TargetPlatform.iOS)
            SizedBox(
              key: ValueKey(mapSize),
              width: mapSize.width,
              height: mapSize.height,
              child: RealMapWidget(
                interactive: false,
                pickupLat: _pickupLat,
                pickupLng: _pickupLng,
                hidePoiIcons: true,
                showControls: false,
                // Requested: "نعناع بلون لوغو" - tints the map's water the
                // same brand mint/green as AppColors.accent (also used
                // app-wide now for bars/buttons/the map pin), instead of
                // Google's default blue.
                tintColorHex: '#00A651',
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  // Requested: one location-refresh control is enough - the
                  // standalone icon button that used to sit here duplicated
                  // the "موقعك الحالي" bar below, which is itself tappable
                  // and already shows a refresh icon - so it's dropped,
                  // along with the logo, replaced by a bouncing brand
                  // name/color ("بلون النعناع تمشي وتجي").
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: SizedBox(height: 32, child: _BrandMarqueeText()),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: _buildLocationBar(),
                  ),
                  // Requested: the ride-request/delivery cards pinned to
                  // the bottom of the screen (just above the nav bar)
                  // instead of sitting right under the location card with
                  // a large empty stretch of map below them.
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: _buildServiceCards(),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// The location "خانة تحديث الموقع" the home screen shows the detected
  /// pickup address in, with a refresh action - separate from the compact
  /// icon-only button in the logo row above (kept for a quick refresh
  /// without needing to read the address), this is the only place on the
  /// home screen that actually shows *where* the app currently thinks the
  /// customer is before they ever open the trip planner.
  Widget _buildLocationBar() {
    final l10n = AppLocalizations.of(context)!;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      elevation: 4,
      shadowColor: AppColors.primaryDark.withOpacity(0.15),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _isLocating ? null : _determinePickup,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              const _IconBadge(
                icon: Icons.location_on_rounded,
                color: AppColors.success,
                size: 36,
                iconSize: 18,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.currentLocationLabel,
                      style: const TextStyle(
                        fontFamily: 'El Messiri',
                        fontSize: 10.5,
                        color: AppColors.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _isLocating
                          ? l10n.locatingInProgress
                          : (_pickupAddress ?? l10n.myCurrentLocation),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'El Messiri',
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: AppColors.darkText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _isLocating
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(
                      Icons.refresh_rounded,
                      color: AppColors.primary,
                      size: 20,
                    ),
            ],
          ),
        ),
      ),
    );
  }

  /// Each service is its own elevated card with a gap between them
  /// (previously one card with hairline dividers between rows) - easier to
  /// scan and matches the spaced-card style used elsewhere in the app
  /// (e.g. WalletScreen's Selefli/subscription banners).
  Widget _buildServiceCards() {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      children: [
        _ServiceCard(
          onTap: _openTripPlanner,
          leadingColor: AppColors.accent,
          leadingIcon: Icons.search_rounded,
          leadingImage: 'assets/images/service_ride_car.png',
          title: l10n.whereToTitle,
          subtitle: l10n.whereToSubtitle,
        ),
        const SizedBox(height: 12),
        _ServiceCard(
          onTap: _startDeliveryRequest,
          leadingColor: AppColors.accent,
          leadingIcon: Icons.local_shipping_rounded,
          leadingImage: 'assets/images/service_delivery_bike.png',
          title: l10n.deliveryServiceTitle,
          subtitle: l10n.deliveryServiceSubtitle,
        ),
      ],
    );
  }

  List<_NavItemData> _navItems(AppLocalizations l10n) => [
    _NavItemData(Icons.home_rounded, l10n.navHome),
    _NavItemData(Icons.history_rounded, l10n.navTrips),
    _NavItemData(Icons.wallet_rounded, l10n.navWallet),
    _NavItemData(Icons.person_rounded, l10n.navProfile),
  ];

  /// Requested: a different shape from the old fully-rounded floating pill
  /// with a margin on every side - now a sheet attached flush to the
  /// bottom and sides of the screen, rounded only at the top two corners.
  /// Its own SafeArea absorbs the home-indicator inset instead of leaving a
  /// visible gap below the bar.
  Widget _buildBottomNavigationBar() {
    final navItems = _navItems(AppLocalizations.of(context)!);
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0x1F000000),
            blurRadius: 18,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (var i = 0; i < navItems.length; i++)
                _NavItem(
                  data: navItems[i],
                  selected: _currentIndex == i,
                  onTap: () => setState(() => _currentIndex = i),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Replaces the old logo badge in the dashboard's top row - requested:
/// drop the logo image, show the brand name as mint-colored text that
/// continuously slides back and forth ("تمشي وتجي") across the row
/// instead of sitting still.
class _BrandMarqueeText extends StatefulWidget {
  const _BrandMarqueeText();

  @override
  State<_BrandMarqueeText> createState() => _BrandMarqueeTextState();
}

class _BrandMarqueeTextState extends State<_BrandMarqueeText>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat(reverse: true);
  late final _slide = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _slide,
      builder: (context, child) => Align(
        alignment: Alignment.lerp(
          Alignment.centerRight,
          Alignment.centerLeft,
          _slide.value,
        )!,
        child: child,
      ),
      child: const Text(
        'Trend Ride Client',
        style: TextStyle(
          fontFamily: 'El Messiri',
          fontWeight: FontWeight.bold,
          fontSize: 17,
          letterSpacing: 0.4,
          color: AppColors.accent,
        ),
      ),
    );
  }
}

/// Small circular tinted icon badge used across the redesigned home
/// dashboard (where-to bar, trip-type chips, delivery row) so every entry
/// point reads as part of the same visual system instead of a bare Icon.
class _IconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;

  const _IconBadge({
    required this.icon,
    required this.color,
    this.size = 38,
    this.iconSize = 18,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, color: color, size: iconSize),
    );
  }
}

/// Same circular badge as [_IconBadge], but clipping a real image (e.g. the
/// car cut from the Trend Ride logo, or the matching delivery bike) instead
/// of a plain Material icon - requested so the ride/delivery service cards
/// show the actual branded vehicle rather than a generic glyph.
class _ImageBadge extends StatelessWidget {
  final String assetPath;
  final double size;

  const _ImageBadge({required this.assetPath, this.size = 42});

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: Image.asset(
        assetPath,
        width: size,
        height: size,
        fit: BoxFit.cover,
      ),
    );
  }
}

/// One of the home dashboard's service entry points - its own elevated,
/// rounded card (see [_CustomerHomeScreenState._buildServiceCards]).
class _ServiceCard extends StatelessWidget {
  final VoidCallback? onTap;
  final Color leadingColor;
  final IconData leadingIcon;
  final String title;
  final String subtitle;

  /// When given, shown instead of [leadingIcon]/[leadingColor] - see
  /// [_ImageBadge].
  final String? leadingImage;

  /// Replaces the trailing arrow - used to show a small spinner in place of
  /// it while a card's action is already running, instead of just
  /// disabling the whole card with no feedback.
  final Widget? trailing;

  const _ServiceCard({
    required this.onTap,
    required this.leadingColor,
    required this.leadingIcon,
    required this.title,
    required this.subtitle,
    this.leadingImage,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      elevation: 6,
      shadowColor: AppColors.primaryDark.withOpacity(0.2),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              leadingImage != null
                  ? _ImageBadge(assetPath: leadingImage!, size: 42)
                  : _IconBadge(icon: leadingIcon, color: leadingColor, size: 42, iconSize: 20),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontFamily: 'El Messiri',
                        fontWeight: FontWeight.bold,
                        fontSize: 14.5,
                        color: AppColors.darkText,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'El Messiri',
                        fontSize: 11.5,
                        color: AppColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              trailing ??
                  const Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 14,
                    color: AppColors.secondaryText,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItemData {
  final IconData icon;
  final String label;
  const _NavItemData(this.icon, this.label);
}

class _NavItem extends StatelessWidget {
  final _NavItemData data;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({required this.data, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // Gold instead of the usual teal on the selected tab - a deliberate,
    // easy-to-spot-in-a-screenshot marker to confirm a build actually
    // reached the device/browser being tested, independent of whatever's
    // going on with the home dashboard's where-to card.
    //
    // Requested a different shape for the bottom bar's controls too - a
    // solid filled pill (icon turns white against it) instead of the old
    // tinted-background-plus-outline, a clearer "this one's active" signal
    // at a glance than an outline alone.
    final iconColor = selected ? Colors.white : AppColors.secondaryText;
    final labelColor = selected ? AppColors.accent : AppColors.secondaryText;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: selected ? AppColors.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(data.icon, color: iconColor, size: 22),
            ),
            const SizedBox(height: 4),
            Text(
              data.label,
              style: TextStyle(
                color: labelColor,
                fontSize: 11,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                fontFamily: 'El Messiri',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
