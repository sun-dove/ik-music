abstract final class IkSongCommentStrings {
  static const title = '歌曲评论';
  static const invalidPagination = '页码和每页条数必须大于零';
  static const missingSong = '这首歌缺少平台歌曲信息，暂时无法读取评论';
  static const localUnavailable = '本地歌曲没有平台评论';
  static const permissionUnavailable = '平台暂未开放这首歌的公开评论';
  static const hotFirstPageOnly = '平台当前仅返回首批热门评论';
  static const qqUnavailable = '暂时无法取得这首 QQ 音乐歌曲的评论信息';
  static const kugouUnavailable = '暂时无法取得这首酷狗歌曲的评论信息';
  static const anonymousUser = '音乐用户';
  static const invalidResponse = '平台返回的评论数据不完整，请重试';
  static const serviceUnavailable = '平台暂时无法提供这首歌的评论';
  static const hot = '热门';
  static const latest = '最新';
  static const emptyHot = '暂时还没有热门评论';
  static const empty = '暂时还没有评论';
  static String platformTotal(String platform, int? total) =>
      '$platform${total == null ? '' : ' · $total 条'}';
  static String likes(int count) => '$count 次赞';
}
