import 'package:flutter/material.dart';

// XCTest 的宿主保持空闲，让原生沙箱边界由各个验收场景独立控制。
void main() {
  runApp(const MaterialApp(home: Scaffold(body: Text('LukMusic 沙箱验收'))));
}
