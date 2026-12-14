import 'package:flutter/material.dart';

import 'presentation/connection/connection_flow_screen.dart';
import 'presentation/theme/app_theme.dart';

class MovvaApp extends StatelessWidget {
  const MovvaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Movva',
      debugShowCheckedModeBanner: false,
      theme: buildMovvaTheme(),
      home: const ConnectionFlowScreen(),
    );
  }
}
