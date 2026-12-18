import 'dart:convert';
import 'package:http/http.dart' as http;

Future<Map<String, dynamic>> fetchJson(Uri uri) async {
  final response = await http.get(uri).timeout(const Duration(seconds: 15));
  if (response.statusCode != 200) throw StateError('天气服务暂不可用');
  return jsonDecode(response.body) as Map<String, dynamic>;
}

Future<List<Map<String, dynamic>>> searchCities(String query) async {
  final data = await fetchJson(
    Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
      'name': query.trim(),
      'count': '5',
      'language': 'zh',
      'format': 'json',
    }),
  );
  return (data['results'] as List? ?? []).cast<Map<String, dynamic>>();
}

String weatherSummary(int code) {
  if (code == 0) return 'Clear';
  if (code <= 3) return 'Cloudy';
  if (code <= 48) return 'Fog';
  if (code <= 67) return 'Rain';
  if (code <= 77) return 'Snow';
  if (code <= 82) return 'Showers';
  if (code <= 86) return 'Snow';
  return 'Thunderstorm';
}

Future<Map<String, dynamic>> cityWeather(Map<String, dynamic> city) async {
  final data = await fetchJson(
    Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': '${city['latitude']}',
      'longitude': '${city['longitude']}',
      'current': 'temperature_2m,weather_code',
      'timeformat': 'unixtime',
    }),
  );
  final current = data['current'] as Map<String, dynamic>;
  final name = city['name'] as String;
  if (utf8.encode(name).length >= 48) throw StateError('城市名称过长');
  return {
    'temperature': current['temperature_2m'],
    'summary': weatherSummary((current['weather_code'] as num).toInt()),
    'city': name,
    'updated_at': current['time'],
  };
}
