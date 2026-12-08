/// UUIDs του BLE GATT protocol για τον αισθητήρα κραδασμού.
///
/// Το service και το «παλιό» χαρακτηριστικό δεδομένων (12 bytes, 3 x float32,
/// 10 Hz) μένουν ίδια με την πρώτη έκδοση, ώστε η εφαρμογή να δουλεύει και με
/// το παλιό firmware. Το firmware v2 προσθέτει στο ίδιο service:
///  - STREAM : πακέτα υψηλού ρυθμού (μορφή: stream_protocol.dart)
///  - STATUS : κείμενο «κλειδί=τιμή» με ρυθμίσεις και στατιστικά (1 Hz)
///  - CONTROL: εντολές κειμένου, π.χ. "rate 4000" (ίδιες με του Serial Monitor)
const String kSensorServiceUuid = '7a8928c7-9093-47c5-83af-203b7dee05a0';
const String kSensorCharacteristicUuid =
    '62be0032-cd32-4d04-a70d-a98fed216d70';
const String kStreamCharacteristicUuid =
    'ebe3cd46-c713-4ceb-98d9-52dcfd2a3f9c';
const String kStatusCharacteristicUuid =
    '12440fa0-76c1-48ad-b1b9-ce562d5c0b7a';
const String kControlCharacteristicUuid =
    'ff2f7a8f-cac7-4ab9-9a97-5f96beb3832b';

/// Wi-Fi: στη λειτουργία Access Point η πλακέτα έχει πάντα αυτή τη διεύθυνση.
const String kWifiDefaultHost = '192.168.4.1';
const int kWifiDefaultPort = 3333;
const String kWifiApSsid = 'VibrationSensor';
const String kWifiApPassword = 'vibration123';
