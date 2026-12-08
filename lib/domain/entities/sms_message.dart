/// SMS message stored in the MiFi router's SIM/device inbox.
class SmsMessage {
  const SmsMessage({
    required this.id,
    required this.sender,
    required this.body,
    required this.receivedAt,
    this.isRead = true,
  });

  final String id;
  final String sender;
  final String body;
  final DateTime receivedAt;
  final bool isRead;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender': sender,
        'body': body,
        'receivedAt': receivedAt.toIso8601String(),
        'isRead': isRead,
      };

  factory SmsMessage.fromJson(Map<String, dynamic> json) {
    return SmsMessage(
      id: json['id'] as String? ?? '',
      sender: json['sender'] as String? ?? '',
      body: json['body'] as String? ?? '',
      receivedAt: DateTime.tryParse(json['receivedAt'] as String? ?? '') ??
          DateTime.now(),
      isRead: json['isRead'] as bool? ?? true,
    );
  }
}
