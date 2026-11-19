import 'package:http/http.dart' as http;

http.Client createSafeHttpClient() => http.Client();

// Browser fetch errors conflate CORS, server failure and a disconnected device.
bool isNetworkOffline(Object error) => false;
