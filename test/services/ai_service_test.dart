import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhidu/services/ai_service.dart';
import 'package:zhidu/services/settings_service.dart';
import 'package:zhidu/models/app_settings.dart';


void main() {
  late AIService aiService;
  late Directory testDir;

  setUpAll(() async {
    testDir = Directory('${Directory.systemTemp.path}/zhidu_ai_service_test');
    if (await testDir.exists()) {
      await testDir.delete(recursive: true);
    }
    await testDir.create(recursive: true);
  });

  setUp(() async {
    SettingsService.resetForTest();
    aiService = AIService();
  });

  group('AIService', () {
    group('singleton', () {
      test('should return same instance', () {
        final service1 = AIService();
        final service2 = AIService();
        expect(identical(service1, service2), isTrue);
      });
    });

    group('init', () {
      test('should load config from SettingsService', () async {
        final settingsFile = File('${testDir.path}/settings_init.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();
        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: 'valid_key',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await aiService.init();

        expect(aiService.isConfigured, isTrue);
      });

      test('should handle missing configuration', () async {
        final settingsFile = File('${testDir.path}/settings_missing.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();

        await aiService.init();

        expect(aiService.isConfigured, isFalse);
      });

      test('should handle invalid apiKey in SettingsService', () async {
        final settingsFile = File('${testDir.path}/settings_invalid.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();
        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: '',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await aiService.init();

        expect(aiService.isConfigured, isFalse);
      });

      test('should handle empty apiKey in SettingsService', () async {
        final settingsFile = File('${testDir.path}/settings_empty_key.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();
        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: 'YOUR_API_KEY_HERE',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await aiService.init();

        expect(aiService.isConfigured, isFalse);
      });
    });

    group('isConfigured', () {
      test('should return false before init', () {
        expect(aiService.isConfigured, isFalse);
      });

      test('should return true after init with valid config', () async {
        final settingsFile = File('${testDir.path}/settings_configured.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();
        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: 'valid_key',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await aiService.init();

        expect(aiService.isConfigured, isTrue);
      });
    });

    group('SettingsService Integration', () {
      test('reloadConfig() loads from SettingsService', () async {
        final settingsFile = File('${testDir.path}/settings.json');
        SettingsService().setTestFilePath(settingsFile.path);

        final aiSettings = AiSettings(
          provider: 'qwen',
          apiKey: 'test_settings_key',
          model: 'qwen-plus',
          baseUrl: 'https://test.com',
        );

        await SettingsService().init();
        await SettingsService().updateAiSettings(aiSettings);

        await aiService.reloadConfig();

        expect(aiService.isConfigured, isTrue);
      });

      test('reloadConfig() handles missing configuration', () async {
        final settingsFile = File('${testDir.path}/nonexistent_settings.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();

        await aiService.reloadConfig();

        expect(aiService.isConfigured, isFalse);
      });

      test('isConfigured reflects SettingsService state', () async {
        final settingsFile = File('${testDir.path}/settings2.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();

        await aiService.reloadConfig();
        expect(aiService.isConfigured, isFalse);

        final validSettings = AiSettings(
          provider: 'qwen',
          apiKey: 'valid_key',
          model: 'qwen-plus',
          baseUrl: 'https://test.com',
        );
        await SettingsService().updateAiSettings(validSettings);
        await aiService.reloadConfig();

        expect(aiService.isConfigured, isTrue);
      });

      test('Changes in SettingsService trigger reload', () async {
        final settingsFile = File('${testDir.path}/settings3.json');
        SettingsService().setTestFilePath(settingsFile.path);

        await SettingsService().init();
        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: 'initial_key',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await aiService.init();
        expect(aiService.isConfigured, isTrue);

        await SettingsService().updateAiSettings(
          AiSettings(
            provider: 'qwen',
            apiKey: '',
            model: 'qwen-plus',
            baseUrl: 'https://test.com',
          ),
        );

        await Future.delayed(Duration(milliseconds: 100));

        expect(aiService.isConfigured, isFalse);
      });

      test('updateConfig updates configuration directly', () async {
        expect(aiService.isConfigured, isFalse);

        final settings = AiSettings(
          provider: 'qwen',
          apiKey: 'direct_key',
          model: 'qwen-plus',
          baseUrl: 'https://test.com',
        );

        aiService.updateConfig(settings);

        expect(aiService.isConfigured, isTrue);
      });
    });

    group('视觉能力判定', () {
      AiSettings settingsWithModel(String model) => AiSettings(
            provider: 'qwen',
            apiKey: 'key',
            model: model,
            baseUrl: 'https://test.com',
          );

      test('模型名兜底：纯文本模型不具备看图能力', () {
        expect(settingsWithModel('qwen-plus').visionByModelName, isFalse);
        expect(settingsWithModel('deepseek-chat').visionByModelName, isFalse);
        expect(settingsWithModel('glm-4-flash').visionByModelName, isFalse);
      });

      test('模型名兜底：视觉模型具备看图能力', () {
        expect(settingsWithModel('qwen-vl-plus').visionByModelName, isTrue);
        expect(settingsWithModel('glm-4v').visionByModelName, isTrue);
        expect(settingsWithModel('gpt-4o').visionByModelName, isTrue);
        expect(settingsWithModel('llava').visionByModelName, isTrue);
        expect(settingsWithModel('minicpm-v').visionByModelName, isTrue);
      });

      test('supportsVision 只读取配置中保存的探测结论', () {
        final settings = AiSettings(
          provider: 'qwen',
          apiKey: 'key',
          model: 'qwen-plus',
          baseUrl: 'https://test.com',
          visionSupported: true,
        );
        aiService.updateConfig(settings);
        expect(aiService.supportsVision, isTrue);

        aiService.updateConfig(settings.copyWith(visionSupported: false));
        expect(aiService.supportsVision, isFalse);
      });

      test('未记录探测结论时 supportsVision 为 false（不猜测）', () {
        aiService.updateConfig(settingsWithModel('qwen-vl-plus'));
        expect(aiService.supportsVision, isFalse);
      });

      test('未配置时 supportsVision 为 false', () {
        expect(aiService.supportsVision, isFalse);
      });

      test('探测结论随配置 JSON 往返保存', () {
        final settings = settingsWithModel('qwen-plus')
            .copyWith(visionSupported: false);
        final restored = AiSettings.fromJson(settings.toJson());
        expect(restored.visionSupported, isFalse);
        expect(restored.provider, 'qwen');
        expect(restored.model, 'qwen-plus');
      });
    });
  });
}
