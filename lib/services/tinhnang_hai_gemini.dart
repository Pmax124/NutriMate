import 'dart:convert';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import '../models/user_profile.dart';
import 'nutrition_service.dart';

class GeminiClient {
  // Nếu bị lỗi 404 "model not found", đổi tên model ở đây
  static const String _model = 'gemini-3.5-flash';

  static const String _systemPrompt =
      'Bạn là NutriBot, chuyên gia dinh dưỡng trong ứng dụng NutriMate. '
      'Luôn trả lời bằng tiếng Việt, ngắn gọn, dễ hiểu, ưu tiên món ăn Việt Nam. '
      'Không đưa ra chẩn đoán y khoa; với vấn đề bệnh lý, khuyên người dùng '
      'gặp bác sĩ hoặc chuyên gia dinh dưỡng. '
      'QUAN TRỌNG: chỉ viết văn bản thuần, KHÔNG dùng ký hiệu Markdown '
      '(không dùng **, ##, ###, ---). Muốn liệt kê thì mỗi ý một dòng bắt đầu '
      'bằng dấu "•". Muốn xuống đoạn thì để một dòng trống.';

  static String? get _apiKey {
    try {
      return dotenv.env['GEMINI_API_KEY'];
    } catch (_) {
      return null; // chưa load được .env
    }
  }

  static bool get hasKey => (_apiKey ?? '').isNotEmpty;

  /// Dọn ký hiệu Markdown còn sót lại để hiển thị gọn trong Text
  static String _clean(String s) {
    return s
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*---+\s*$', multiLine: true), '')
        .replaceAll('**', '')
        .replaceAll(RegExp(r'^\s*[\*\-]\s+', multiLine: true), '• ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// Gọi Gemini, trả về text. Ném Exception nếu lỗi.
  static Future<String> _generate(String prompt) async {
    final key = _apiKey;
    if (key == null || key.isEmpty) {
      throw Exception('missing_key');
    }

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$_model:generateContent',
    );

    final res = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': key,
          },
          body: jsonEncode({
            'systemInstruction': {
              'parts': [
                {'text': _systemPrompt}
              ]
            },
            'contents': [
              {
                'role': 'user',
                'parts': [
                  {'text': prompt}
                ]
              }
            ],
            'generationConfig': {
              'temperature': 0.7,
              'maxOutputTokens': 8192,
            },
          }),
        )
        .timeout(const Duration(seconds: 60));

    if (res.statusCode != 200) {
      print('Gemini phản hồi ${res.statusCode}: ${utf8.decode(res.bodyBytes)}');
      throw Exception('http_${res.statusCode}');
    }

    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final parts = data['candidates']?[0]?['content']?['parts'];
    if (parts is! List || parts.isEmpty) {
      throw Exception('empty_response');
    }

    // Ghép tất cả phần text (bỏ qua phần không phải text)
    final text = parts
        .map((p) => p is Map && p['text'] is String ? p['text'] as String : '')
        .join()
        .trim();

    if (text.isEmpty) {
      throw Exception('empty_response');
    }
    return _clean(text);
  }

  static String _goalText(String? goal) {
    if (goal == 'lose') return 'giảm cân';
    if (goal == 'gain') return 'tăng cân / tăng cơ';
    return 'duy trì cân nặng';
  }

  static String _profileText(UserProfile? p) {
    if (p == null) return 'Chưa có thông tin hồ sơ người dùng.';
    final t = NutritionService.calculateTarget(p);
    return 'Hồ sơ người dùng: giới tính ${p.gender == 'male' ? 'nam' : 'nữ'}, '
        '${p.age} tuổi, cao ${p.heightCm} cm, nặng ${p.weightKg} kg, '
        'mục tiêu: ${_goalText(p.goal)}. '
        'Mục tiêu mỗi ngày: ${t.calories} kcal, protein ${t.protein}g, '
        'carb ${t.carbs}g, chất béo ${t.fat}g.';
  }

  static String _friendlyError(Object e) {
    final s = e.toString();
    print('Gemini lỗi: $s'); // giúp xem lỗi thật trong terminal
    if (s.contains('missing_key')) {
      return '⚠️ Chưa cấu hình GEMINI_API_KEY trong file .env.';
    }
    if (s.contains('http_429')) {
      return '⏳ AI đang quá tải hoặc hết hạn mức miễn phí. Bạn thử lại sau ít phút nhé.';
    }
    if (s.contains('http_400') || s.contains('http_403')) {
      return '🔑 API key không hợp lệ hoặc không được phép. Kiểm tra lại key trong .env.';
    }
    if (s.contains('http_404')) {
      return '⚠️ Không tìm thấy model AI. Kiểm tra lại tên model trong code.';
    }
    if (s.contains('empty_response')) {
      return '🤔 AI chưa trả lời được câu này, bạn thử hỏi lại nhé.';
    }
    if (s.contains('TimeoutException')) {
      return '⏳ AI phản hồi quá lâu, bạn thử lại nhé.';
    }
    return '❌ Không kết nối được AI. Kiểm tra mạng và thử lại.';
  }

  /// Dùng cho màn NutriBot
  static Future<String> chat(String message, UserProfile? profile) async {
    try {
      return await _generate('${_profileText(profile)}\n\nCâu hỏi: $message');
    } catch (e) {
      return _friendlyError(e);
    }
  }

  /// Dùng cho màn Thực đơn AI
  static Future<String> suggestMealPlan(UserProfile? profile) async {
    try {
      return await _generate(
        '${_profileText(profile)}\n\n'
        'Hãy gợi ý thực đơn 1 ngày gồm 4 bữa (sáng, trưa, tối, phụ), '
        'mỗi món ghi rõ khẩu phần và số kcal ước tính, '
        'cuối cùng ghi tổng kcal trong ngày. Dùng món ăn Việt Nam phổ biến.',
      );
    } catch (e) {
      return _friendlyError(e);
    }
  }
}