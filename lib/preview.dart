import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// معاينة صفحة HTML. الروابط الخارجية مقفولة عشان الصفحة ما تنقلكش لمكان تاني
class PreviewPage extends StatefulWidget {
  const PreviewPage({super.key, required this.html, required this.title});
  final String html, title;
  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  late final controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..setBackgroundColor(Colors.white)
    ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (r) => r.url.startsWith('about:') || r.url.startsWith('data:')
            ? NavigationDecision.navigate
            : NavigationDecision.prevent))
    ..loadHtmlString(widget.html);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title, textDirection: TextDirection.ltr), actions: [
          IconButton(tooltip: 'من الأول', onPressed: () => controller.loadHtmlString(widget.html), icon: const Icon(Icons.refresh)),
        ]),
        body: SafeArea(child: WebViewWidget(controller: controller)),
      );
}
