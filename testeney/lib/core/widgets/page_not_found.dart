import 'package:flutter/material.dart';
import 'package:testeney/i18n/translations.g.dart';

class PageNotFound extends StatelessWidget {
  const PageNotFound({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Text(t.page_not_found.title),
      ),
    );
  }
}
