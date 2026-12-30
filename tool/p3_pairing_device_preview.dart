import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/pages/continuity_pairing_page.dart';
import 'package:pocket_agent/store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(
    title: 'Lumo P3 pairing QA',
    home: ContinuityPairingPage(store: AppStore()),
  ));
}
