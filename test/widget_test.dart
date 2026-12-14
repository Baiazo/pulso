import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movva/app.dart';

void main() {
  testWidgets('MovvaApp sobe sem erro e mostra a tela de abertura', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: MovvaApp()));
    await tester.pump();

    expect(find.text('MOVVA'), findsOneWidget);
    expect(find.text('CONECTAR UM ADAPTADOR'), findsOneWidget);
  });
}
