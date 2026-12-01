import 'dart:convert';

import '../../../chat/data/models/article_message_item.dart';
import '../../../chat/data/models/template_message_content.dart';

import '../../../../core/utils/message_text_formatter.dart';

Map<String, dynamic> asMap(Object? value) {
  if (value is Map) {
    return value.cast<String, dynamic>();
  }
  return const <String, dynamic>{};
}

int? asInt(Object? value) =>
    value is num ? value.toInt() : int.tryParse('$value');

DateTime? asDate(Object? value) {
  if (value is String) return DateTime.tryParse(value)?.toLocal();
  if (value is num) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt()).toLocal();
  }
  return null;
}

String firstNonEmpty(List<Object?> values) {
  for (final value in values) {
    final text = value?.toString().trim() ?? '';
    if (text.isNotEmpty) {
      return text;
    }
  }
  return '';
}

String messagePreview(Object? content) {
  if (content is String) return content.trim();
  if (content is Map) {
    return firstNonEmpty(<Object?>[
      content['text'],
      content['content'],
      content['message'],
    ]);
  }
  return content?.toString().trim() ?? '';
}

String messageContentType(Map<String, dynamic> message) {
  if (message['isRollbacked'] == true || message['rollbackTime'] != null) {
    return '';
  }
  return switch (asInt(message['messageType'])) {
    1 => '[系统]',
    2 => '[图片]',
    3 => '[语音]',
    4 => '[视频]',
    5 => '[文件]',
    6 => '[链接]',
    7 => '[位置]',
    8 => '[名片]',
    10 => '[HTML]',
    11 => '[文章]',
    12 => '[聊天记录]',
    13 => '[模板消息]',
    _ => '',
  };
}

String messageContentText(Map<String, dynamic> message) {
  if (message['isRollbacked'] == true || message['rollbackTime'] != null) {
    return '消息已撤回';
  }
  final content = asMap(message['content']);
  return switch (asInt(message['messageType'])) {
    0 ||
    1 => stripMessageTags(firstNonEmpty([content['text'], content['content']])),
    3 => content['time']?.toString() ?? '',
    5 => content['fileName']?.toString() ?? '',
    6 => firstNonEmpty([content['title'], content['url']]),
    10 || 12 => content['title']?.toString() ?? '',
    11 => _articlePreview(message['content']),
    13 => stripMessageTags(templateFallbackText(content['fallbackText'])),
    20 => formatCallSummary(
      content,
      fallbackName: firstNonEmpty([
        message['senderDisplayName'],
        message['senderName'],
        asMap(asMap(message['senderSessionUnit'])['owner'])['name'],
      ]),
    ),
    null => stripMessageTags(messagePreview(message['content'])),
    _ => '',
  };
}

String formatCallSummary(
  Map<String, dynamic> content, {
  String? fallbackName,
  bool isMine = false,
}) {
  final type = asInt(content['mediaType'] ?? content['MediaType']);
  final mode = asInt(content['callMode'] ?? content['CallMode']);
  final seconds =
      asInt(content['durationSeconds'] ?? content['DurationSeconds']) ?? 0;
  final reason = (content['endReason'] ?? content['EndReason'])?.toString();
  final connectedAt = content['connectedAt'] ?? content['ConnectedAt'];
  final caller = isMine
      ? '我'
      : firstNonEmpty([
          content['initiatorName'],
          content['InitiatorName'],
          fallbackName,
          '联系人',
        ]);
  final label = '${mode == 2 ? '群组' : ''}${type == 2 ? '视频通话' : '语音通话'}';
  final outcome = switch (reason) {
    '1' => '已挂断',
    '2' => '呼叫已取消',
    '3' => '已拒接',
    '4' => '忙线',
    '5' => '无人接听',
    '6' => '网络异常',
    '7' => '通话权限已撤销',
    _ => '',
  };
  return [
    '$caller 发起$label',
    if (outcome.isNotEmpty) outcome,
    if (seconds > 0 || connectedAt != null)
      '通话时长 ${seconds ~/ 60} 分 ${seconds % 60} 秒',
  ].join(' · ');
}

Map<String, dynamic> decodeJsonObject(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw const FormatException('Friends.raw is not an object');
  }
  return decoded.cast<String, dynamic>();
}

String _articlePreview(Object? content) {
  final items = ArticleMessageItem.fromContent(content);
  if (items.isEmpty) return '文章内容不可用';
  final title = items.first.title.isEmpty ? '文章' : items.first.title;
  return stripMessageTags(
    '$title${items.length > 1 ? ' 等${items.length}篇' : ''}',
  );
}

String encodeJson(Map<String, dynamic> value) => jsonEncode(value);

int? millis(Object? value) => asDate(value)?.millisecondsSinceEpoch;
