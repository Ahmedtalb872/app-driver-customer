import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../config/supabase_config.dart';
import 'google_api_android_headers.dart';
import 'route_estimator.dart';

/// Real road-based routing via the Google Directions API - actual distance,
/// duration, and a turn-following polyline instead of
/// [HaversineRouteEstimator]'s straight line. Returns null on any failure
/// (missing/invalid key, no network, no route found, API error) rather than
/// throwing, so callers can fall back to [HaversineRouteEstimator] the same
/// way they already handle a failed price fetch.
///
/// On web, calls Google directly: a browser-side request would fail since
/// Google's Directions API sends no CORS headers, so this instead routes
/// through the `get-directions` Supabase Edge Function - the same CORS
/// workaround [GooglePlacesSearchService] already uses for place search.
/// [apiKey] is irrelevant on that path (the edge function has its own
/// server-side key) and can be left empty.
///
/// Off web, reuses the same Android-restricted Maps SDK key already used
/// natively (see android/app/build.gradle.kts) for this direct REST call
/// too, by attaching the X-Android-Package/X-Android-Cert headers Google's
/// API checks an Android-app-restricted key against - see
/// https://developers.google.com/maps/api-security-best-practices. No
/// separate Directions-specific key or restriction needed, only "Directions
/// API" added to the same key's API restrictions in Google Cloud Console.
class GoogleDirectionsRouteEstimator {
  const GoogleDirectionsRouteEstimator({required this.apiKey});

  final String apiKey;

  Future<RouteEstimate?> estimate({
    required LatLng pickup,
    required LatLng destination,
  }) async {
    if (kIsWeb) return _estimateViaEdgeFunction(pickup, destination);
    if (apiKey.isEmpty) {
      debugPrint(
        'GoogleDirectionsRouteEstimator: GOOGLE_MAPS_API_KEY is empty - '
        'falling back to the straight-line estimate for every ride until '
        'it is set in .env',
      );
      return null;
    }

    try {
      final uri = Uri.https(
        'maps.googleapis.com',
        '/maps/api/directions/json',
        {
          'origin': '${pickup.latitude},${pickup.longitude}',
          'destination': '${destination.latitude},${destination.longitude}',
          'mode': 'driving',
          'key': apiKey,
        },
      );
      final response = await http
          .get(uri, headers: googleApiAndroidHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        // Visible via `adb logcat` or `flutter run`'s console - every call
        // to this falls back to HaversineRouteEstimator's straight line on
        // any failure (see the class doc comment), completely silently
        // otherwise, which made a real misconfiguration (API not enabled,
        // billing not set up, a bad key restriction, ...) indistinguishable
        // from "it just works sometimes" - this one HTTP line usually names
        // the exact cause in [response.body] (e.g. "This API project is not
        // authorized to use this API", "You must enable Billing").
        debugPrint(
          'GoogleDirectionsRouteEstimator: HTTP ${response.statusCode}: '
          '${response.body}',
        );
        return null;
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['status'] != 'OK') {
        debugPrint(
          'GoogleDirectionsRouteEstimator: status=${body['status']} '
          'error_message=${body['error_message']}',
        );
        return null;
      }

      final routes = body['routes'] as List;
      if (routes.isEmpty) return null;
      final legs = (routes.first as Map<String, dynamic>)['legs'] as List;
      if (legs.isEmpty) return null;
      final leg = legs.first as Map<String, dynamic>;

      final distanceMeters = (leg['distance']['value'] as num).toDouble();
      final durationSeconds = (leg['duration']['value'] as num).toDouble();
      final encodedPolyline =
          (routes.first as Map<String, dynamic>)['overview_polyline']['points']
              as String;

      return RouteEstimate(
        distanceKm: distanceMeters / 1000,
        durationMinutes: (durationSeconds / 60).round().clamp(1, 999),
        polyline: _decodePolyline(encodedPolyline),
        isEstimate: false,
      );
    } catch (e) {
      debugPrint('GoogleDirectionsRouteEstimator: $e');
      return null;
    }
  }

  Future<RouteEstimate?> _estimateViaEdgeFunction(
    LatLng pickup,
    LatLng destination,
  ) async {
    try {
      final response = await SupabaseConfig.client.functions.invoke(
        'get-directions',
        body: {
          'originLat': pickup.latitude,
          'originLng': pickup.longitude,
          'destLat': destination.latitude,
          'destLng': destination.longitude,
        },
      );
      final data = response.data;
      if (data is! Map) return null;
      final distanceMeters = (data['distanceMeters'] as num?)?.toDouble();
      final durationSeconds = (data['durationSeconds'] as num?)?.toDouble();
      final encodedPolyline = data['polyline'] as String?;
      if (distanceMeters == null || durationSeconds == null) {
        debugPrint('GoogleDirectionsRouteEstimator (web): ${data['error']}');
        return null;
      }
      return RouteEstimate(
        distanceKm: distanceMeters / 1000,
        durationMinutes: (durationSeconds / 60).round().clamp(1, 999),
        polyline: encodedPolyline != null
            ? _decodePolyline(encodedPolyline)
            : [pickup, destination],
        isEstimate: false,
      );
    } catch (e) {
      debugPrint('GoogleDirectionsRouteEstimator (web): $e');
      return null;
    }
  }

  /// Decodes Google's polyline encoding (the same compact algorithm every
  /// Google routing/roads API returns) into a point list.
  List<LatLng> _decodePolyline(String encoded) {
    final points = <LatLng>[];
    var index = 0;
    var lat = 0;
    var lng = 0;

    while (index < encoded.length) {
      var shift = 0;
      var result = 0;
      int b;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lat += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lng += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);

      points.add(LatLng(lat / 1e5, lng / 1e5));
    }
    return points;
  }
}
