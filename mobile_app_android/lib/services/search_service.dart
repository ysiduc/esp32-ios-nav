import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/goong_config.dart';
import '../config/mapbox_config.dart';
import '../models/route_model.dart';
import 'goong_service.dart';
import 'apple_maps_service.dart';

class SearchService {
  static const String _photonBaseUrl = 'https://photon.komoot.io';
  static const String _nominatimBaseUrl = 'https://nominatim.openstreetmap.org';

  // Optional Google Places API Key (can be set by user in Settings or dynamically)
  static String? googleApiKey;

  /// Mapbox Geocoding API v6 - Primary Search (fast, Vietnamese-friendly)
  Future<List<MapPlace>> _executeMapboxQuery(
    String query, {
    LatLng? nearLocation,
  }) async {
    if (!MapboxConfig.isConfigured) return [];
    try {
      final url = MapboxConfig.geocodingUrl(
        query: query,
        proximityLng: nearLocation?.longitude,
        proximityLat: nearLocation?.latitude,
        limit: 10,
      );

      final response = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode != 200) return [];

      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final features = data['features'] as List? ?? [];

      return features.map<MapPlace>((f) {
        final props = (f['properties'] as Map<String, dynamic>?) ?? {};
        final coords = (f['geometry'] as Map<String, dynamic>?)?['coordinates'] as List?;
        final context = props['context'] as Map<String, dynamic>? ?? {};

        final lat = coords != null ? (coords[1] as num).toDouble() : 0.0;
        final lng = coords != null ? (coords[0] as num).toDouble() : 0.0;
        final coord = LatLng(lat, lng);

        final name = f['text'] as String? ??
            props['name'] as String? ??
            f['place_name'] as String? ??
            props['full_address'] as String? ??
            'Địa điểm';
        final placeName = f['place_name'] as String? ??
            props['full_address'] as String? ??
            props['place_formatted'] as String? ??
            name;
        final placeType = (f['place_type'] as List?)?.firstOrNull as String? ??
            props['feature_type'] as String? ??
            props['kind'] as String? ??
            'place';

        double? dist;
        if (nearLocation != null) {
          const distCalc = Distance();
          dist = distCalc.as(LengthUnit.Meter, nearLocation, coord);
        }

        return MapPlace(
          name: name,
          displayName: placeName,
          coordinate: coord,
          type: placeType,
          category: (context['category'] as String?) ?? placeType,
          distanceMeters: dist,
        );
      }).where((p) => p.coordinate.latitude != 0).toList();
    } catch (_) {
      return [];
    }
  }

  Future<MapPlace?> _executeMapboxReverse(LatLng location) async {
    if (!MapboxConfig.isConfigured) return null;
    try {
      final apiKey = MapboxConfig.maptilerApiKey;
      final url =
          'https://api.maptiler.com/geocoding/${location.longitude},${location.latitude}.json?key=$apiKey&language=vi';
      final response = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return null;

      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final features = data['features'] as List? ?? [];
      if (features.isEmpty) return null;

      final f = features.first as Map<String, dynamic>;
      final placeName = f['place_name'] as String? ?? '';
      final text = f['text'] as String? ?? (placeName.isNotEmpty ? placeName.split(',').first.trim() : 'Vị trí đã ghim');

      if (placeName.isNotEmpty) {
        return MapPlace(
          name: text,
          displayName: placeName,
          coordinate: location,
          type: (f['place_type'] as List?)?.firstOrNull as String? ?? 'place',
          category: 'poi',
        );
      }
    } catch (_) {}
    return null;
  }


  // Common Vietnamese city/province suffixes and prefixes
  static const List<String> _vietnamCityKeywords = [
    'hà nội', 'ha noi', 'tp hà nội', 'tp ha noi', 'hn',
    'hồ chí minh', 'ho chi minh', 'tp hồ chí minh', 'tp ho chi minh', 'tphcm', 'tp hcm', 'hcm', 'sài gòn', 'sai gon',
    'đà nẵng', 'da nang', 'tp đà nẵng',
    'hải phòng', 'hai phong', 'tp hải phòng',
    'cần thơ', 'can tho', 'tp cần thơ',
    'quảng ninh', 'quang ninh', 'hạ long', 'ha long',
    'bình dương', 'binh duong', 'thủ dầu một',
    'đồng nai', 'dong nai', 'biên hòa', 'bien hoa',
    'khánh hòa', 'khanh hoa', 'nha trang',
    'thừa thiên huế', 'thua thien hue', 'huế', 'hue',
    'bắc ninh', 'bac ninh',
    'hải dương', 'hai duong',
    'hưng yên', 'hung yen',
    'thái nguyên', 'thai nguyen',
    'vũng tàu', 'vung tau', 'bà rịa vũng tàu',
    'nam định', 'nam dinh',
    'thái bình', 'thai binh',
    'ninh bình', 'ninh binh',
    'thanh hóa', 'thanh hoa',
    'nghệ an', 'nghe an', 'vinh',
    'hà tĩnh', 'ha tinh',
    'quảng bình', 'quang binh',
    'quảng trị', 'quang tri',
    'quảng nam', 'quang nam', 'hội an', 'hoi an',
    'quảng ngãi', 'quang ngai',
    'bình định', 'binh dinh', 'quy nhơn', 'quy nhon',
    'phú yên', 'phu yen', 'tuy hòa', 'tuy hoa',
    'lâm đồng', 'lam dong', 'đà lạt', 'da lat',
    'việt nam', 'viet nam', 'vietnam', 'vn',
  ];

  /// Curated High-Precision Vietnamese POI & Landmark Database
  /// Guarantees instant 100% accurate results for top places in Vietnam
  static final List<MapPlace> _vietnameseLandmarks = [
    // --- Hà Nội & Tuyến Phố Trọng Điểm ---
    MapPlace(
      name: 'Phố Nguyễn Hữu Thọ',
      displayName: 'Phố Nguyễn Hữu Thọ, Hoàng Liệt, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9702, 105.8345),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Phố Định Công',
      displayName: 'Phố Định Công, Phường Định Công, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9882, 105.8398),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Phố Đại Từ',
      displayName: 'Phố Đại Từ, Đại Kim, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9765, 105.8378),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Nguyễn Cảnh Dị',
      displayName: 'Đường Nguyễn Cảnh Dị, Định Công, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9812, 105.8395),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Cầu Sông Lừ',
      displayName: 'Cầu Sông Lừ, Phố Định Công, Phương Liệt, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9855, 105.8415),
      type: 'bridge',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Giải Phóng',
      displayName: 'Đường Giải Phóng, Phương Liệt, Thanh Xuân, Hà Nội',
      coordinate: const LatLng(20.9950, 105.8420),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Trường Chinh',
      displayName: 'Đường Trường Chinh, Khương Mai, Thanh Xuân, Hà Nội',
      coordinate: const LatLng(21.0018, 105.8315),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Nguyễn Trãi',
      displayName: 'Đường Nguyễn Trãi, Thượng Đình, Thanh Xuân, Hà Nội',
      coordinate: const LatLng(20.9958, 105.8115),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Cầu Giấy',
      displayName: 'Đường Cầu Giấy, Dịch Vọng, Cầu Giấy, Hà Nội',
      coordinate: const LatLng(21.0335, 105.7950),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Keangnam Hanoi Landmark 72',
      displayName: 'Tòa nhà Keangnam Landmark 72, Đường Phạm Hùng, Mễ Trì, Nam Từ Liêm, Hà Nội',
      coordinate: const LatLng(21.016922, 105.783688),
      type: 'building',
      category: 'commercial',
    ),
    MapPlace(
      name: 'Sân bay Quốc tế Nội Bài (HAN)',
      displayName: 'Sân bay Quốc tế Nội Bài, Xã Phú Minh, Huyện Sóc Sơn, Hà Nội',
      coordinate: const LatLng(21.2187, 105.8042),
      type: 'aeroway',
      category: 'aerodrome',
    ),
    MapPlace(
      name: 'Bến xe Mỹ Đình',
      displayName: 'Số 20 Đường Phạm Hùng, Mỹ Đình 2, Nam Từ Liêm, Hà Nội',
      coordinate: const LatLng(21.0282, 105.7778),
      type: 'bus_station',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Bến xe Giáp Bát',
      displayName: 'Km 6 Đường Giải Phóng, Giáp Bát, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9789, 105.8428),
      type: 'bus_station',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Bến xe Nước Ngầm',
      displayName: 'Số 1 Ngọc Hồi, Hoàng Liệt, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9634, 105.8422),
      type: 'bus_station',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Hồ Hoàn Kiếm (Hồ Gươm)',
      displayName: 'Hồ Hoàn Kiếm, Phố Đinh Tiên Hoàng, Hàng Trống, Hoàn Kiếm, Hà Nội',
      coordinate: const LatLng(21.0285, 105.8542),
      type: 'water',
      category: 'tourism',
    ),
    MapPlace(
      name: 'Hồ Tây',
      displayName: 'Hồ Tây, Quận Tây Hồ, Hà Nội',
      coordinate: const LatLng(21.0558, 105.8247),
      type: 'water',
      category: 'natural',
    ),
    MapPlace(
      name: 'Lăng Chủ tịch Hồ Chí Minh',
      displayName: 'Số 2 Hùng Vương, Điện Bàn, Ba Đình, Hà Nội',
      coordinate: const LatLng(21.0368, 105.8347),
      type: 'memorial',
      category: 'tourism',
    ),
    MapPlace(
      name: 'Sân vận động Quốc gia Mỹ Đình',
      displayName: 'Đường Lê Đức Thọ, Mỹ Đình 1, Nam Từ Liêm, Hà Nội',
      coordinate: const LatLng(21.0205, 105.7639),
      type: 'stadium',
      category: 'leisure',
    ),
    MapPlace(
      name: 'Trung tâm Hội nghị Quốc gia',
      displayName: 'Số 57 Đường Phạm Hùng, Mễ Trì, Nam Từ Liêm, Hà Nội',
      coordinate: const LatLng(21.0069, 105.7877),
      type: 'convention_center',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Lotte Center Hà Nội (Lotte Liễu Giai)',
      displayName: 'Số 54 Liễu Giai, Cống Vị, Ba Đình, Hà Nội',
      coordinate: const LatLng(21.0333, 105.8139),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Lotte Mall Tây Hồ',
      displayName: 'Số 272 Đường Võ Chí Công, Phú Thượng, Tây Hồ, Hà Nội',
      coordinate: const LatLng(21.0772, 105.8083),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Vincom Center Bà Triệu',
      displayName: 'Số 191 Bà Triệu, Lê Đại Hành, Hai Bà Trưng, Hà Nội',
      coordinate: const LatLng(21.0116, 105.8497),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Vincom Mega Mall Royal City',
      displayName: 'Số 72A Nguyễn Trãi, Thượng Đình, Thanh Xuân, Hà Nội',
      coordinate: const LatLng(21.0028, 105.8157),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Vincom Mega Mall Times City',
      displayName: 'Số 458 Minh Khai, Vĩnh Tuy, Hai Bà Trưng, Hà Nội',
      coordinate: const LatLng(20.9947, 105.8678),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Aeon Mall Long Biên',
      displayName: 'Số 27 Cổ Linh, Long Biên, Hà Nội',
      coordinate: const LatLng(21.0264, 105.8978),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Aeon Mall Hà Đông',
      displayName: 'Khu đô thị Dương Nội, Dương Nội, Hà Đông, Hà Nội',
      coordinate: const LatLng(20.9786, 105.7533),
      type: 'mall',
      category: 'shop',
    ),
    MapPlace(
      name: 'Bệnh viện Bạch Mai',
      displayName: 'Số 78 Giải Phóng, Phương Mai, Đống Đa, Hà Nội',
      coordinate: const LatLng(21.0033, 105.8419),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Bệnh viện Hữu nghị Việt Đức',
      displayName: 'Số 40 Tràng Thi, Hàng Bông, Hoàn Kiếm, Hà Nội',
      coordinate: const LatLng(21.0298, 105.8481),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Bệnh viện Trung ương Quân đội 108',
      displayName: 'Số 1 Trần Hưng Đạo, Bạch Đằng, Hai Bà Trưng, Hà Nội',
      coordinate: const LatLng(21.0189, 105.8603),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Bệnh viện Nhi Trung ương',
      displayName: 'Số 18/879 La Thành, Láng Thượng, Đống Đa, Hà Nội',
      coordinate: const LatLng(21.0242, 105.8078),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Đại học Bách Khoa Hà Nội',
      displayName: 'Số 1 Đại Cồ Việt, Bách Khoa, Hai Bà Trưng, Hà Nội',
      coordinate: const LatLng(21.0051, 105.8433),
      type: 'university',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Đại học Quốc gia Hà Nội (Cầu Giấy)',
      displayName: 'Số 144 Xuân Thủy, Dịch Vọng Hậu, Cầu Giấy, Hà Nội',
      coordinate: const LatLng(21.0378, 105.7828),
      type: 'university',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Đại học Kinh tế Quốc dân (NEU)',
      displayName: 'Số 207 Giải Phóng, Đồng Tâm, Hai Bà Trưng, Hà Nội',
      coordinate: const LatLng(21.0006, 105.8428),
      type: 'university',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Ga Hà Nội (Ga Hàng Cỏ)',
      displayName: 'Số 120 Lê Duẩn, Văn Miếu, Đống Đa, Hà Nội',
      coordinate: const LatLng(21.0245, 105.8411),
      type: 'station',
      category: 'railway',
    ),

    // --- TP. Hồ Chí Minh ---
    MapPlace(
      name: 'Tòa nhà Landmark 81',
      displayName: 'Số 720A Điện Biên Phủ, Phường 22, Bình Thạnh, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7952, 106.7218),
      type: 'building',
      category: 'commercial',
    ),
    MapPlace(
      name: 'Sân bay Quốc tế Tân Sơn Nhất (SGN)',
      displayName: 'Đường Trường Sơn, Phường 2, Tân Bình, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.8185, 106.6588),
      type: 'aeroway',
      category: 'aerodrome',
    ),
    MapPlace(
      name: 'Chợ Bến Thành',
      displayName: 'Đường Lê Lợi, Phường Bến Thành, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7725, 106.6980),
      type: 'marketplace',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Phố đi bộ Nguyễn Huệ',
      displayName: 'Đường Nguyễn Huệ, Phường Bến Nghé, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7740, 106.7033),
      type: 'pedestrian',
      category: 'highway',
    ),
    MapPlace(
      name: 'Bến xe Miền Đông mới',
      displayName: 'Số 501 Hoàng Hữu Nam, Long Bình, TP. Thủ Đức, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.8806, 106.8222),
      type: 'bus_station',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Bến xe Miền Tây',
      displayName: 'Số 395 Kinh Dương Vương, An Lạc, Bình Tân, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7381, 106.6111),
      type: 'bus_station',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Bệnh viện Chợ Rẫy',
      displayName: 'Số 201B Nguyễn Chí Thanh, Phường 12, Quận 5, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7578, 106.6597),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Bệnh viện Từ Dũ',
      displayName: 'Số 284 Cống Quỳnh, Phạm Ngũ Lão, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7686, 106.6853),
      type: 'hospital',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Đại học Bách Khoa TP.HCM',
      displayName: 'Số 268 Lý Thường Kiệt, Phường 14, Quận 10, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7722, 106.6578),
      type: 'university',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Đại học Quốc gia TP.HCM (Làng Đại học Thủ Đức)',
      displayName: 'Phường Linh Trung, TP. Thủ Đức, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.8756, 106.8006),
      type: 'university',
      category: 'amenity',
    ),
    MapPlace(
      name: 'Tòa nhà Bitexco Financial Tower',
      displayName: 'Số 2 Hải Triều, Bến Nghé, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7717, 106.7044),
      type: 'building',
      category: 'commercial',
    ),
    MapPlace(
      name: 'Dinh Độc Lập (Hội trường Thống Nhất)',
      displayName: 'Số 135 Nam Kỳ Khởi Nghĩa, Bến Thành, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7770, 106.6953),
      type: 'historic',
      category: 'tourism',
    ),
    MapPlace(
      name: 'Nhà thờ Đức Bà Sài Gòn',
      displayName: 'Số 1 Công xã Paris, Bến Nghé, Quận 1, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7798, 106.6990),
      type: 'church',
      category: 'tourism',
    ),
    MapPlace(
      name: 'Ga Sài Gòn',
      displayName: 'Số 1 Nguyễn Thông, Phường 9, Quận 3, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7828, 106.6775),
      type: 'station',
      category: 'railway',
    ),

    // --- Đà Nẵng ---
    MapPlace(
      name: 'Sân bay Quốc tế Đà Nẵng (DAD)',
      displayName: 'Đường Duy Tân, Hòa Thuận Tây, Hải Châu, Đà Nẵng',
      coordinate: const LatLng(16.0539, 108.1994),
      type: 'aeroway',
      category: 'aerodrome',
    ),
    MapPlace(
      name: 'Cầu Rồng Đà Nẵng',
      displayName: 'Đường Nguyễn Văn Linh, Phước Ninh, Hải Châu, Đà Nẵng',
      coordinate: const LatLng(16.0611, 108.2272),
      type: 'bridge',
      category: 'tourism',
    ),
    MapPlace(
      name: 'Bãi biển Mỹ Khê',
      displayName: 'Đường Võ Nguyên Giáp, Phước Mỹ, Sơn Trà, Đà Nẵng',
      coordinate: const LatLng(16.0594, 108.2464),
      type: 'beach',
      category: 'natural',
    ),

    // --- Tuyến đường & Khu đô thị phổ biến ---
    MapPlace(
      name: 'Phố Định Công',
      displayName: 'Phố Định Công, Phường Định Công, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9886, 105.8361),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Số 96 Phố Định Công',
      displayName: 'Số 96 Phố Định Công, Phương Liệt, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9902, 105.8398),
      type: 'building',
      category: 'address',
    ),
    MapPlace(
      name: 'Khu đô thị Đại Kim - Định Công',
      displayName: 'KĐT Mới Đại Kim, Định Công, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9782, 105.8298),
      type: 'suburb',
      category: 'place',
    ),
    MapPlace(
      name: 'Cầu Sông Lừ',
      displayName: 'Cầu Sông Lừ, Phố Định Công, Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9832, 105.8425),
      type: 'bridge',
      category: 'transportation',
    ),
    MapPlace(
      name: 'Đường Nguyễn Hữu Cảnh',
      displayName: 'Đường Nguyễn Hữu Cảnh, Phường 22, Bình Thạnh, TP. Hồ Chí Minh',
      coordinate: const LatLng(10.7915, 106.7125),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Cầu Giấy',
      displayName: 'Đường Cầu Giấy, Phường Quan Hoa, Cầu Giấy, Hà Nội',
      coordinate: const LatLng(21.0345, 105.7985),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Giải Phóng',
      displayName: 'Đường Giải Phóng, Phương Mai, Đống Đa & Hoàng Mai, Hà Nội',
      coordinate: const LatLng(20.9950, 105.8415),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Nguyễn Trãi',
      displayName: 'Đường Nguyễn Trãi, Thanh Xuân Trung, Thanh Xuân, Hà Nội',
      coordinate: const LatLng(20.9958, 105.8085),
      type: 'street',
      category: 'highway',
    ),
    MapPlace(
      name: 'Đường Phạm Hùng',
      displayName: 'Đường Phạm Hùng, Mễ Trì, Nam Từ Liêm, Hà Nội',
      coordinate: const LatLng(21.0185, 105.7815),
      type: 'street',
      category: 'highway',
    ),
  ];

  // Persistent recent searches cache
  static const String _recentSearchesPrefKey = 'ysiducnaga_recent_searches_v1';
  static const int _maxRecentSearches = 20;
  static final List<MapPlace> _recentSearches = [];
  static bool _recentSearchesLoaded = false;
  static Future<void>? _loadRecentFuture;
  static int _historyEpoch = 0;
  static final ValueNotifier<int> recentSearchesVersion = ValueNotifier<int>(0);

  List<MapPlace> get recentSearches => List.unmodifiable(_recentSearches);

  static bool _isSamePlace(MapPlace a, MapPlace b) {
    if (a.placeId != null &&
        a.placeId!.isNotEmpty &&
        b.placeId != null &&
        b.placeId!.isNotEmpty &&
        a.placeId == b.placeId) {
      return true;
    }
    final bool sameName =
        a.name.trim().toLowerCase() == b.name.trim().toLowerCase();
    final bool sameDisplay =
        a.displayName.trim().toLowerCase() == b.displayName.trim().toLowerCase();
    if (sameName && sameDisplay) return true;
    final bool aHasCoord = a.coordinate.latitude != 0 || a.coordinate.longitude != 0;
    final bool bHasCoord = b.coordinate.latitude != 0 || b.coordinate.longitude != 0;
    if (aHasCoord &&
        bHasCoord &&
        (a.coordinate.latitude - b.coordinate.latitude).abs() < 0.0001 &&
        (a.coordinate.longitude - b.coordinate.longitude).abs() < 0.0001) {
      return true;
    }
    return false;
  }

  static List<MapPlace> _decodeRecentList(List<String> rawList) {
    final decoded = <MapPlace>[];
    for (final itemStr in rawList) {
      try {
        final map = jsonDecode(itemStr) as Map<String, dynamic>;
        final name = (map['name'] as String? ?? '').trim();
        if (name.isEmpty) continue;
        final lat = (map['lat'] as num?)?.toDouble() ?? 0.0;
        final lng = (map['lng'] as num?)?.toDouble() ?? 0.0;
        decoded.add(MapPlace(
          name: name,
          displayName: (map['displayName'] as String?)?.trim().isNotEmpty == true
              ? (map['displayName'] as String).trim()
              : name,
          coordinate: LatLng(lat, lng),
          type: map['type'] as String?,
          category: map['category'] as String?,
          placeId: map['placeId'] as String?,
        ));
      } catch (_) {}
    }
    return decoded;
  }

  static Future<void> _persistRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = _recentSearches.map((p) {
        return jsonEncode({
          'name': p.name,
          'displayName': p.displayName,
          'lat': p.coordinate.latitude,
          'lng': p.coordinate.longitude,
          'type': p.type,
          'category': p.category,
          'placeId': p.placeId,
        });
      }).toList(growable: false);
      await prefs.setStringList(_recentSearchesPrefKey, encoded);
    } catch (_) {}
  }

  Future<void> loadRecentSearches({bool force = false}) async {
    if (_recentSearchesLoaded && !force) return;
    if (_loadRecentFuture != null && !force) {
      return _loadRecentFuture!;
    }
    final int startEpoch = _historyEpoch;
    final future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final rawList = prefs.getStringList(_recentSearchesPrefKey) ?? const <String>[];
        final loaded = _decodeRecentList(rawList);
        if (_historyEpoch != startEpoch) {
          // A mutation happened while reading from disk; merge disk items behind newer entries.
          for (final diskItem in loaded) {
            if (_recentSearches.length >= _maxRecentSearches) break;
            if (!_recentSearches.any((cur) => _isSamePlace(cur, diskItem))) {
              _recentSearches.add(diskItem);
            }
          }
          _recentSearchesLoaded = true;
          recentSearchesVersion.value++;
          await _persistRecentSearches();
          return;
        }
        _recentSearches
          ..clear()
          ..addAll(loaded.take(_maxRecentSearches));
        _recentSearchesLoaded = true;
        recentSearchesVersion.value++;
      } catch (_) {
        _recentSearchesLoaded = true;
      } finally {
        _loadRecentFuture = null;
      }
    }();
    _loadRecentFuture = future;
    return future;
  }

  Future<void> addRecentSearch(MapPlace place) async {
    final cleanName = place.name.trim();
    if (cleanName.isEmpty) return;

    _historyEpoch++;
    _recentSearches.removeWhere((p) => _isSamePlace(p, place));
    _recentSearches.insert(0, place);
    if (_recentSearches.length > _maxRecentSearches) {
      _recentSearches.removeRange(_maxRecentSearches, _recentSearches.length);
    }
    recentSearchesVersion.value++;

    if (!_recentSearchesLoaded) {
      await loadRecentSearches();
    }
    await _persistRecentSearches();
  }

  Future<void> removeRecentSearch(MapPlace place) async {
    _historyEpoch++;
    _recentSearches.removeWhere((p) => _isSamePlace(p, place));
    recentSearchesVersion.value++;
    if (!_recentSearchesLoaded) {
      _recentSearchesLoaded = true;
    }
    await _persistRecentSearches();
  }

  Future<void> clearRecentSearches() async {
    _historyEpoch++;
    _recentSearches.clear();
    _recentSearchesLoaded = true;
    recentSearchesVersion.value++;
    await _persistRecentSearches();
  }

  @visibleForTesting
  static void resetRecentSearchesCacheForTest() {
    _recentSearches.clear();
    _recentSearchesLoaded = false;
    _loadRecentFuture = null;
    _historyEpoch++;
  }

  /// Remove Vietnamese diacritics for ultra-flexible search
  static String removeDiacritics(String str) {
    const vietnameseMap = {
      'a': 'áàảãạăắằẳẵặâấầẩẫậ',
      'A': 'ÁÀẢÃẠĂẮẰẲẴẶÂẤẦẨẪẬ',
      'd': 'đ',
      'D': 'Đ',
      'e': 'éèẻẽẹêếềểễệ',
      'E': 'ÉÈẺẼẸÊẾỀỂỄỆ',
      'i': 'íìỉĩị',
      'I': 'ÍÌỈĨỊ',
      'o': 'óòỏõọôốồổỗộơớờởỡợ',
      'O': 'ÓÒỎÕỌÔỐỒỔỖỘƠỚỜỞỠỢ',
      'u': 'úùủũụưứừửữự',
      'U': 'ÚÙỦŨỤƯỨỪỬỮỰ',
      'y': 'ýỳỷỹỵ',
      'Y': 'ÝỲỶỸỴ'
    };
    String result = str;
    vietnameseMap.forEach((nonAccent, accents) {
      for (int i = 0; i < accents.length; i++) {
        result = result.replaceAll(accents[i], nonAccent);
      }
    });
    return result;
  }

  /// Strip city suffixes like "hà nội", "tphcm", "đà nẵng" from search query
  static String stripCitySuffix(String query) {
    String q = query.trim();
    for (final city in _vietnamCityKeywords) {
      final pattern = RegExp('(\\s*[,\\-]?\\s*\\b${RegExp.escape(city)}\\b)', caseSensitive: false);
      q = q.replaceAll(pattern, '').trim();
    }
    return q.isEmpty ? query.trim() : q;
  }

  /// Instant 0ms Local Offline POI Database Search
  List<MapPlace> searchInstantLocal(String query, {LatLng? nearLocation}) {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return [];

    final unaccented = removeDiacritics(cleanQuery).toLowerCase();
    final strippedCity = stripCitySuffix(cleanQuery);
    final strippedCityUnaccented = removeDiacritics(strippedCity).toLowerCase();

    final results = <MapPlace>[];
    final seen = <String>{};

    for (final landmark in _vietnameseLandmarks) {
      final lName = landmark.name.toLowerCase();
      final lNameUnaccented = removeDiacritics(landmark.name).toLowerCase();
      final lDisplayUnaccented = removeDiacritics(landmark.displayName).toLowerCase();

      if (lName.contains(cleanQuery.toLowerCase()) ||
          lNameUnaccented.contains(unaccented) ||
          lNameUnaccented.contains(strippedCityUnaccented) ||
          lDisplayUnaccented.contains(unaccented) ||
          unaccented.contains(lNameUnaccented)) {
        final key = '${landmark.name}_${landmark.coordinate.latitude.toStringAsFixed(4)}'.toLowerCase();
        if (!seen.contains(key)) {
          seen.add(key);
          if (nearLocation != null) {
            const distanceCalculator = Distance();
            final dist = distanceCalculator.as(LengthUnit.Meter, nearLocation, landmark.coordinate);
            results.add(MapPlace(
              name: landmark.name,
              displayName: landmark.displayName,
              coordinate: landmark.coordinate,
              type: landmark.type,
              category: landmark.category,
              distanceMeters: dist,
            ));
          } else {
            results.add(landmark);
          }
        }
      }
    }

    if (nearLocation != null) {
      results.sort((a, b) => (a.distanceMeters ?? 999999).compareTo(b.distanceMeters ?? 999999));
    }
    return results;
  }

  static String cleanStreetKeyword(String raw) {
    var s = raw.split(',').first.trim().toLowerCase();
    s = s.replaceAll(RegExp(r'^(phố|pho|đường|duong|ngõ|ngo|hẻm|hem|đ\.|p\.|d\.)\s+'), '').trim();
    s = s.replaceAll(RegExp(r'^\d+[a-zA-Z]?(\/\d+[a-zA-Z]?)?\s*'), '').trim();
    s = s.replaceAll(RegExp(r'^(phố|pho|đường|duong|ngõ|ngo|hẻm|hem|đ\.|p\.|d\.)\s+'), '').trim();
    return removeDiacritics(s).toLowerCase().trim();
  }

  static bool isExactStreetMatch(String candidateName, String targetStreet) {
    final t = cleanStreetKeyword(targetStreet);
    if (t.isEmpty) return false;

    final cFull = cleanStreetKeyword(candidateName);
    if (cFull == t) return true;

    final segments = candidateName.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
    for (final seg in segments) {
      if (cleanStreetKeyword(seg) == t) {
        return true;
      }
    }

    return false;
  }

  /// Ultra-Fast Multi-Engine Search with POI Database, Nominatim & Photon
  Future<List<MapPlace>> searchPlaces(
    String query, {
    LatLng? nearLocation,
  }) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return [];

    // Check if query is a direct coordinate (e.g., "20.976077, 105.835849" or "20.976077 105.835849")
    final coordMatch = RegExp(r'^(-?\d{1,3}\.\d+)[,\s]+(-?\d{1,3}\.\d+)$').firstMatch(cleanQuery);
    if (coordMatch != null) {
      final lat = double.tryParse(coordMatch.group(1)!);
      final lon = double.tryParse(coordMatch.group(2)!);
      if (lat != null && lon != null && lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180) {
        final point = LatLng(lat, lon);
        final rev = await reverseGeocode(point);
        return [
          MapPlace(
            name: rev.name.isNotEmpty && rev.name != 'Vị trí đã ghim'
                ? rev.name
                : 'Tọa độ: ${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}',
            displayName: rev.displayName.isNotEmpty
                ? rev.displayName
                : 'Tọa độ: ${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}',
            coordinate: point,
            type: 'coordinate',
            category: 'pin',
            distanceMeters: nearLocation != null ? const Distance().as(LengthUnit.Meter, nearLocation, point) : null,
          )
        ];
      }
    }

    final unaccented = removeDiacritics(cleanQuery).toLowerCase();
    final strippedCity = stripCitySuffix(cleanQuery);
    final strippedCityUnaccented = removeDiacritics(strippedCity).toLowerCase();

    final mergedResults = <MapPlace>[];
    final seenKeys = <String>{};

    void addPlace(MapPlace p) {
      final key = (p.placeId != null && p.placeId!.isNotEmpty)
          ? 'goong_id_${p.placeId}'
          : '${p.name}_${p.coordinate.latitude.toStringAsFixed(4)}_${p.coordinate.longitude.toStringAsFixed(4)}'.toLowerCase();
      if (!seenKeys.contains(key)) {
        seenKeys.add(key);
        // Calculate distance only if coordinate is valid (non-zero)
        if (p.distanceMeters == null &&
            nearLocation != null &&
            (p.coordinate.latitude != 0 || p.coordinate.longitude != 0)) {
          const distanceCalculator = Distance();
          final dist = distanceCalculator.as(LengthUnit.Meter, nearLocation, p.coordinate);
          mergedResults.add(MapPlace(
            name: p.name,
            displayName: p.displayName,
            coordinate: p.coordinate,
            type: p.type,
            category: p.category,
            distanceMeters: dist,
            placeId: p.placeId,
          ));
        } else {
          mergedResults.add(p);
        }
      }
    }

    // -------------------------------------------------------------
    // Step 1: Ưu tiên số 1 - Tìm kiếm địa điểm bằng Goong Map API (chính xác số nhà, ngõ ngách, địa danh VN)
    // -------------------------------------------------------------
    if (GoongConfig.hasRestApiKey) {
      try {
        final goongPlaces = await GoongService().searchPlaces(cleanQuery, nearLocation: nearLocation, limit: 12);
        if (goongPlaces.isNotEmpty) {
          for (final p in goongPlaces) {
            addPlace(p);
          }
          // Bổ sung các địa danh nổi tiếng nội bộ khớp từ khóa xuống dưới kết quả Goong
          if (cleanQuery.length >= 2) {
            for (final landmark in _vietnameseLandmarks) {
              final lName = landmark.name.toLowerCase();
              final lNameUnaccented = removeDiacritics(landmark.name).toLowerCase();
              if (lName.contains(cleanQuery.toLowerCase()) ||
                  lNameUnaccented.contains(unaccented) ||
                  lNameUnaccented.contains(strippedCityUnaccented)) {
                addPlace(landmark);
              }
            }
          }
          return mergedResults.take(15).toList();
        }
      } catch (_) {}
    }

    // -------------------------------------------------------------
    // Step 1B: Bổ sung địa danh nội bộ & Fallback sang Apple Maps Search nếu Goong hết quota hoặc lỗi mạng
    // -------------------------------------------------------------
    if (cleanQuery.length >= 2) {
      for (final landmark in _vietnameseLandmarks) {
        final lName = landmark.name.toLowerCase();
        final lNameUnaccented = removeDiacritics(landmark.name).toLowerCase();

        if (lName.contains(cleanQuery.toLowerCase()) ||
            lNameUnaccented.contains(unaccented) ||
            lNameUnaccented.contains(strippedCityUnaccented)) {
          addPlace(landmark);
        }
      }
    }

    if (AppleMapsService.isSupported) {
      try {
        final applePlaces = await AppleMapsService().searchPlaces(cleanQuery, nearLocation: nearLocation, limit: 15);
        if (applePlaces.isNotEmpty) {
          for (final p in applePlaces) {
            addPlace(p);
          }
          mergedResults.sort((a, b) {
            final scoreA = _calculateRelevanceScore(cleanQuery, a.name, a.displayName, a.distanceMeters);
            final scoreB = _calculateRelevanceScore(cleanQuery, b.name, b.displayName, b.distanceMeters);
            return scoreB.compareTo(scoreA);
          });
          return mergedResults.take(15).toList();
        }
      } catch (_) {}
    }

    // -------------------------------------------------------------
    // Step 2: Extract house number if user types "157 nguyễn cảnh", "96 định công", "12/4 láng hạ"
    // -------------------------------------------------------------
    final houseNumRegex = RegExp(r'^(\d+[a-zA-Z]?(\/\d+[a-zA-Z]?)?)\s+(.+)$');
    final match = houseNumRegex.firstMatch(strippedCity);
    String? houseNumber;
    String? streetNamePart;
    if (match != null) {
      houseNumber = match.group(1);
      streetNamePart = match.group(3)?.trim();
    }

    final streetKeyword = streetNamePart != null ? cleanStreetKeyword(streetNamePart) : '';

    // -------------------------------------------------------------
    // Step 3: Concurrently Query Photon (OSM POIs/Streets) & MapTiler
    // -------------------------------------------------------------
    final futures = <Future<List<MapPlace>>>[];
    final cityHint = _detectCityHint(nearLocation);

    // A. Photon Search (Very rich OpenStreetMap coverage for Vietnamese POIs, restaurants, schools, addresses)
    futures.add(_executePhotonQuery(cleanQuery, nearLocation: nearLocation));
    if (strippedCity != cleanQuery) {
      futures.add(_executePhotonQuery(strippedCity, nearLocation: nearLocation));
    }
    if (streetKeyword.isNotEmpty && streetKeyword != cleanQuery) {
      futures.add(_executePhotonQuery(streetKeyword, nearLocation: nearLocation));
    }
    if (cityHint != null && !cleanQuery.toLowerCase().contains(cityHint.toLowerCase())) {
      futures.add(_executePhotonQuery('$cleanQuery, $cityHint', nearLocation: nearLocation));
    }

    // B. MapTiler Search (Official administrative areas & major streets)
    if (MapboxConfig.isConfigured) {
      futures.add(_executeMapboxQuery(cleanQuery, nearLocation: nearLocation));
      if (strippedCity != cleanQuery) {
        futures.add(_executeMapboxQuery(strippedCity, nearLocation: nearLocation));
      }
      if (streetKeyword.isNotEmpty && streetKeyword != cleanQuery) {
        futures.add(_executeMapboxQuery(streetKeyword, nearLocation: nearLocation));
      }
      if (cityHint != null && !cleanQuery.toLowerCase().contains(cityHint.toLowerCase())) {
        futures.add(_executeMapboxQuery('$cleanQuery, $cityHint', nearLocation: nearLocation));
      }
    }

    final queryBatches = await Future.wait(futures).timeout(
      const Duration(seconds: 4),
      onTimeout: () => [],
    );

    for (final batch in queryBatches) {
      for (final p in batch) {
        addPlace(p);
      }
    }

    // If query had a house number, check if a real place already matches before synthesizing
    if (houseNumber != null) {
      // 1. Check if any place ALREADY returned has this exact house number and street!
      MapPlace? realHouseMatch;
      for (final p in mergedResults) {
        final hasNum = p.name.contains(houseNumber) || p.displayName.contains(houseNumber);
        final matchesStreet = streetKeyword.isEmpty ||
            isExactStreetMatch(p.name, streetKeyword) ||
            isExactStreetMatch(p.displayName, streetKeyword);
        if (hasNum && matchesStreet) {
          realHouseMatch = p;
          break;
        }
      }

      if (realHouseMatch != null) {
        // We ALREADY have the real exact place! Promote it to #1 and DO NOT synthesize fake coordinates!
        mergedResults.remove(realHouseMatch);
        mergedResults.insert(0, realHouseMatch);
      } else {
        // Only synthesize if NO real place with this house number exists!
        final matchingStreets = mergedResults.where((p) {
          final isStreet = p.type == 'street' ||
              p.type == 'residential' ||
              p.type == 'secondary' ||
              p.type == 'primary' ||
              p.type == 'tertiary' ||
              p.type == 'trunk' ||
              p.type == 'address' ||
              p.type == 'way' ||
              p.category == 'highway' ||
              p.name.toLowerCase().contains('phố') ||
              p.name.toLowerCase().contains('đường') ||
              p.name.toLowerCase().contains('ngõ') ||
              p.name.toLowerCase().contains('hẻm') ||
              p.displayName.toLowerCase().contains('phố') ||
              p.displayName.toLowerCase().contains('đường');

          if (!isStreet) return false;
          if (streetKeyword.isNotEmpty) {
            return isExactStreetMatch(p.name, streetKeyword) || isExactStreetMatch(p.displayName, streetKeyword);
          }
          return true;
        }).toList();

        if (matchingStreets.isNotEmpty) {
          List<MapPlace> candidateSegments = matchingStreets;
          if (nearLocation != null) {
            const distCalc = Distance();
            final nearby = matchingStreets.where((s) {
              final d = distCalc.as(LengthUnit.Meter, nearLocation, s.coordinate);
              return d < 50000; // within 50km
            }).toList();
            if (nearby.isNotEmpty) {
              candidateSegments = nearby;
            }
          }

          final bestStreet = _estimateStreetPosition(candidateSegments, houseNumber);

          final baseStreetName = bestStreet.name
              .replaceAll(RegExp(r'^Số\s+\w+\s+', caseSensitive: false), '')
              .replaceAll(RegExp(r'^\d+\s+', caseSensitive: false), '')
              .trim();
          final customName = '$houseNumber $baseStreetName';
          final customDisplay = bestStreet.displayName.contains(bestStreet.name)
              ? bestStreet.displayName.replaceFirst(bestStreet.name, customName)
              : '$customName, ${bestStreet.displayName}';

          double? dist;
          if (nearLocation != null) {
            const distCalc = Distance();
            dist = distCalc.as(LengthUnit.Meter, nearLocation, bestStreet.coordinate);
          }

          mergedResults.insert(
            0,
            MapPlace(
              name: customName,
              displayName: customDisplay,
              coordinate: bestStreet.coordinate,
              type: 'house',
              category: 'building',
              distanceMeters: dist,
            ),
          );
        }
      }
    }

    // Secondary Fallback: Nominatim if still completely empty
    if (mergedResults.isEmpty) {
      final nomList = await _executeNominatimQuery(query, nearLocation: nearLocation);
      for (final p in nomList) {
        addPlace(p);
      }
    }

    // -------------------------------------------------------------
    // Step 4: Intelligent Relevance & Proximity Scoring
    // Exact match & high textual overlap always beat a nearby unrelated street!
    // -------------------------------------------------------------
    mergedResults.sort((a, b) {
      final scoreA = _calculateRelevanceScore(
        cleanQuery,
        a.name,
        a.displayName,
        a.distanceMeters,
        houseNumber: houseNumber,
        streetKeyword: streetKeyword,
      );
      final scoreB = _calculateRelevanceScore(
        cleanQuery,
        b.name,
        b.displayName,
        b.distanceMeters,
        houseNumber: houseNumber,
        streetKeyword: streetKeyword,
      );
      return scoreB.compareTo(scoreA); // Highest score first!
    });

    return mergedResults.take(15).toList();
  }

  /// Composite scoring algorithm: textual similarity (primary) + distance (secondary)
  double _calculateRelevanceScore(
    String query,
    String name,
    String displayName,
    double? distanceMeters, {
    String? houseNumber,
    String? streetKeyword,
  }) {
    final q = removeDiacritics(query).toLowerCase().trim();
    final n = removeDiacritics(name).toLowerCase().trim();
    final d = removeDiacritics(displayName).toLowerCase().trim();

    double score = 0.0;

    // Massive boost if candidate matches house number and street keyword
    if (houseNumber != null && houseNumber.isNotEmpty) {
      final hasNum = name.contains(houseNumber) || displayName.contains(houseNumber);
      if (hasNum) {
        score += 300.0;
        if (streetKeyword != null && streetKeyword.isNotEmpty &&
            (isExactStreetMatch(name, streetKeyword) || isExactStreetMatch(displayName, streetKeyword))) {
          score += 200.0; // Total +500 for matching both exact house and street
        }
      } else if (streetKeyword != null && streetKeyword.isNotEmpty) {
        if (!isExactStreetMatch(name, streetKeyword) && !isExactStreetMatch(displayName, streetKeyword)) {
          score -= 100.0;
        }
      }
    }

    if (q == n) {
      score += 150.0;
    } else if (n.startsWith(q)) {
      score += 100.0;
    } else if (n.contains(q)) {
      score += 80.0;
    } else if (d.contains(q)) {
      score += 50.0;
    } else {
      final qWords = q.split(RegExp(r'\s+')).where((w) => w.length >= 2).toSet();
      final nWords = n.split(RegExp(r'\s+')).where((w) => w.length >= 2).toSet();
      final overlap = qWords.intersection(nWords).length;
      score += overlap * 25.0;
    }

    if (distanceMeters != null) {
      final distKm = distanceMeters / 1000.0;
      if (distKm <= 15.0) {
        // Boost places in the user's immediate vicinity/city (up to +30 points)
        score += (30.0 - (distKm * 1.8));
      } else {
        // Strong penalty for places in far away provinces (e.g. 35km away loses 40+ points)
        score -= (distKm - 15.0) * 2.0;
      }
    }

    return score;
  }

  Future<List<MapPlace>> _executePhotonQuery(
    String query, {
    LatLng? nearLocation,
    bool useBbox = true,
  }) async {
    try {
      var urlStr = '$_photonBaseUrl/api?q=${Uri.encodeComponent(query)}&limit=15';
      if (useBbox) {
        urlStr += '&bbox=102.14,8.18,109.46,23.39';
      }
      if (nearLocation != null) {
        urlStr += '&lat=${nearLocation.latitude}&lon=${nearLocation.longitude}';
      }

      final response = await http.get(
        Uri.parse(urlStr),
        headers: {'User-Agent': 'ESP32_Smart_Navigator/2.0'},
      ).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final features = data['features'] as List? ?? [];
        return _parsePhotonFeatures(features, nearLocation);
      }
    } catch (_) {}
    return [];
  }

  Future<List<MapPlace>> _executeNominatimQuery(
    String query, {
    LatLng? nearLocation,
  }) async {
    try {
      final url = Uri.parse(
        '$_nominatimBaseUrl/search?format=json&q=${Uri.encodeComponent(query)}&countrycodes=vn&addressdetails=1&limit=10&accept-language=vi',
      );

      final response = await http.get(
        url,
        headers: {'User-Agent': 'ESP32_Smart_Navigator/2.0 (contact@esp32nav.app)'},
      ).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final list = jsonDecode(utf8.decode(response.bodyBytes)) as List? ?? [];
        return list.map<MapPlace>((item) {
          final lat = double.tryParse(item['lat']?.toString() ?? '0') ?? 0.0;
          final lon = double.tryParse(item['lon']?.toString() ?? '0') ?? 0.0;
          final coord = LatLng(lat, lon);
          final displayName = item['display_name'] as String? ?? 'Địa điểm';
          final name = item['name'] as String? ?? displayName.split(',').first.trim();

          double? dist;
          if (nearLocation != null) {
            const distanceCalculator = Distance();
            dist = distanceCalculator.as(LengthUnit.Meter, nearLocation, coord);
          }

          return MapPlace(
            name: name,
            displayName: displayName,
            coordinate: coord,
            type: item['type'] as String?,
            category: item['class'] as String?,
            distanceMeters: dist,
          );
        }).toList();
      }
    } catch (_) {}
    return [];
  }

  /// Search by predefined category around current location
  Future<List<MapPlace>> searchCategory(
    QuickSearchCategory category, {
    required LatLng nearLocation,
  }) async {
    try {
      final queryKeywords = category.query.split(',');
      final primaryKeyword = queryKeywords.first.trim();
      return await searchPlaces(primaryKeyword, nearLocation: nearLocation);
    } catch (_) {
      return [];
    }
  }

  List<MapPlace> _parsePhotonFeatures(List features, LatLng? nearLocation) {
    return features.map<MapPlace>((f) {
      final geometry = f['geometry'] as Map<String, dynamic>;
      final coords = geometry['coordinates'] as List;
      final lon = (coords[0] as num).toDouble();
      final lat = (coords[1] as num).toDouble();
      final coord = LatLng(lat, lon);

      final props = f['properties'] as Map<String, dynamic>;
      final rawName = props['name'] as String? ?? '';
      final houseNumber = props['housenumber'] as String? ?? '';
      final street = props['street'] as String? ?? '';
      final district = props['district'] as String? ?? '';
      final city = props['city'] as String? ?? props['state'] as String? ?? '';

      // Determine smart title
      String name;
      if (houseNumber.isNotEmpty && street.isNotEmpty) {
        if (rawName.isNotEmpty && rawName != street && !rawName.contains(houseNumber)) {
          name = 'Số $houseNumber $street ($rawName)';
        } else {
          name = 'Số $houseNumber $street';
        }
      } else if (rawName.isNotEmpty) {
        name = rawName;
      } else if (street.isNotEmpty) {
        name = street;
      } else if (district.isNotEmpty) {
        name = district;
      } else {
        name = 'Địa điểm';
      }

      final addressParts = <String>[];
      if (street.isNotEmpty && !name.contains(street)) {
        addressParts.add(street);
      }
      if (district.isNotEmpty && !name.contains(district)) {
        addressParts.add(district);
      }
      if (city.isNotEmpty && !name.contains(city)) {
        addressParts.add(city);
      }

      final fullDisplayName = addressParts.isNotEmpty
          ? '$name, ${addressParts.join(', ')}'
          : name;

      double? dist;
      if (nearLocation != null) {
        const distanceCalculator = Distance();
        dist = distanceCalculator.as(LengthUnit.Meter, nearLocation, coord);
      }

      return MapPlace(
        name: name,
        displayName: fullDisplayName,
        coordinate: coord,
        type: props['osm_value'] as String? ?? props['type'] as String?,
        category: props['osm_key'] as String?,
        distanceMeters: dist,
      );
    }).toList();
  }

  /// Reverse Geocode Coordinates to Human-Readable Vietnamese Address
  Future<MapPlace> reverseGeocode(LatLng location) async {
    // 0. Try Goong Map Geocode first (chính xác số nhà, ngõ ngách theo chuẩn Việt Nam)
    if (GoongConfig.hasRestApiKey) {
      try {
        final goongPlace = await GoongService().reverseGeocode(location);
        if (goongPlace != null) return goongPlace;
      } catch (_) {}
    }

    // 1. Try MapTiler Reverse first (instant, high accuracy for Vietnam)
    final maptilerPlace = await _executeMapboxReverse(location);
    if (maptilerPlace != null) {
      return maptilerPlace;
    }

    // 2. Try Nominatim second for rich address components
    try {
      final url = Uri.parse(
        '$_nominatimBaseUrl/reverse?format=json&lat=${location.latitude}&lon=${location.longitude}&accept-language=vi',
      );
      final response = await http.get(
        url,
        headers: {'User-Agent': 'ESP32_Smart_Navigator/2.0 (contact@esp32nav.app)'},
      ).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final displayName = data['display_name'] as String? ?? '';
        final name = data['name'] as String? ?? displayName.split(',').first.trim();
        if (displayName.isNotEmpty) {
          return MapPlace(
            name: name.isNotEmpty ? name : 'Vị trí đã ghim',
            displayName: displayName,
            coordinate: location,
            type: data['type'] as String?,
            category: data['class'] as String?,
          );
        }
      }
    } catch (_) {}

    // Fallback to Photon Reverse
    try {
      final url = Uri.parse(
        '$_photonBaseUrl/reverse?lat=${location.latitude}&lon=${location.longitude}',
      );
      final response = await http.get(
        url,
        headers: {'User-Agent': 'ESP32_Smart_Navigator/2.0'},
      ).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final features = data['features'] as List? ?? [];
        if (features.isNotEmpty) {
          final props = features.first['properties'] as Map<String, dynamic>;
          final rawName = props['name'] as String? ?? '';
          final houseNumber = props['housenumber'] as String? ?? '';
          final street = props['street'] as String? ?? '';
          final district = props['district'] as String? ?? '';
          final city = props['city'] as String? ?? props['state'] as String? ?? '';

          String name;
          if (houseNumber.isNotEmpty && street.isNotEmpty) {
            name = 'Số $houseNumber $street';
          } else if (rawName.isNotEmpty) {
            name = rawName;
          } else if (street.isNotEmpty) {
            name = street;
          } else if (district.isNotEmpty) {
            name = district;
          } else {
            name = 'Vị trí đã ghim';
          }

          final addressParts = <String>[];
          if (street.isNotEmpty && !name.contains(street)) addressParts.add(street);
          if (district.isNotEmpty && !name.contains(district)) addressParts.add(district);
          if (city.isNotEmpty && !name.contains(city)) addressParts.add(city);

          final fullDisplayName = addressParts.isNotEmpty
              ? '$name, ${addressParts.join(', ')}'
              : name;

          return MapPlace(
            name: name,
            displayName: fullDisplayName,
            coordinate: location,
            type: props['osm_value'] as String?,
            category: props['osm_key'] as String?,
          );
        }
      }
    } catch (_) {}

    return MapPlace(
      name: 'Vị trí đã ghim',
      displayName: 'Tọa độ: ${location.latitude.toStringAsFixed(4)}, ${location.longitude.toStringAsFixed(4)}',
      coordinate: location,
    );
  }

  String? _detectCityHint(LatLng? nearLocation) {
    if (nearLocation == null) return null;
    final lat = nearLocation.latitude;
    final lon = nearLocation.longitude;
    if (lat >= 20.5 && lat <= 21.6 && lon >= 105.3 && lon <= 106.3) {
      return 'Hà Nội';
    } else if (lat >= 10.3 && lat <= 11.3 && lon >= 106.2 && lon <= 107.2) {
      return 'Hồ Chí Minh';
    } else if (lat >= 15.8 && lat <= 16.3 && lon >= 107.9 && lon <= 108.5) {
      return 'Đà Nẵng';
    }
    return null;
  }

  MapPlace _estimateStreetPosition(List<MapPlace> segments, String houseNumStr) {
    if (segments.length == 1) return segments.first;
    final num = int.tryParse(RegExp(r'^\d+').firstMatch(houseNumStr)?.group(0) ?? '') ?? 1;

    // Filter outliers (keep only segments within 5km of the first segment)
    const distCalc = Distance();
    final firstCoord = segments.first.coordinate;
    final validSegments = segments.where((s) => distCalc.as(LengthUnit.Meter, firstCoord, s.coordinate) < 5000).toList();
    if (validSegments.isEmpty) return segments.first;

    // Sort by latitude (North-South in Vietnam)
    final sorted = List<MapPlace>.from(validSegments)..sort((a, b) => a.coordinate.latitude.compareTo(b.coordinate.latitude));

    // Map house number to percentile index (e.g. 1 -> 0%, 50 -> 15%, 150 -> 45%, 350+ -> 100%)
    final double ratio = (num / 350.0).clamp(0.0, 1.0);
    final targetIndex = ((sorted.length - 1) * ratio).round().clamp(0, sorted.length - 1);
    return sorted[targetIndex];
  }
}
