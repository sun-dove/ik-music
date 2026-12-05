/// 音乐库嵌入与搜索空态的可选改版文案。
abstract final class IkLibraryRevisionStrings {
  static const hotSearch = '热门搜索';
  static const hotSearchSource = 'QQ 音乐热搜';
  static const hotSearchEmpty = '暂时没有可用的热搜词';
  static const recommendationSelection = '推荐精选';
  static const recommendationHint = '来自各平台当前推荐，点击即可播放';
  static const browseRecommendations = '查看全部推荐';
  static const playlistSource = '歌单来源';
  static const localPlaylists = '本机歌单';
  static const recommendationPlatform = '推荐平台';
  static const expandHotSearch = '展开全部';
  static const collapseHotSearch = '收起';
  static const compactRecommendationHint = '选择平台查看推荐，点击歌曲即可播放';
  static const recommendationTimeout = '推荐加载超时，请重试';
  static String hotSearchPreview(int count) => '前 10 个，共 $count 个热词';
  static String hotSearchTotal(int count) => '共 $count 个热词';
  static const retry = '重试';
  static const localMusic = '本地音乐';
  static const smartPlaylists = '智能歌单';
  static const addToPlaylist = '加入歌单';
  static const matchedLyrics = '已匹配歌词';
  static const alsoOnline = '在线曲库中也有';
  static const cancel = '取消';
  static const selectAll = '全选';
  static const batchAdd = '加歌单';
  static const removeFromLibrary = '移出曲库';
  static String selectedTracks(int count) => '已选 $count 首';

  static const loginAgain = '重新登录';
  static const goLogin = '去登录';
  static const accountManagement = '账号管理';
  static String platformLoginExpired(String platform) => '$platform登录已过期';
  static String platformLoginForPlaylists(String platform) =>
      '登录$platform后查看歌单';
  static const noPageMatches = '本页没有匹配的歌曲';
  static const pageSearch = '在本页搜索歌曲、歌手或专辑';
  static const clearFilter = '清空筛选';
  static String platformLikesSynced(String platform, int count) =>
      '$platform收藏已同步，共 $count 首';
  static const multipleKugouLikes = '酷狗返回了多个同名喜欢歌单，请在我的歌单中打开查看';
  static String partiallyLoaded(int count, String message) =>
      '已读取 $count 首，$message';
  static const localEmpty = '本地音乐库为空';
  static const chooseFolder = '选择文件夹';
  static const rescan = '重新扫描';
  static const chooseFolderFirst = '尚未选择文件夹';
  static const localSearch = '搜索本地歌曲、歌手或专辑';
  static const descending = '降序';
  static const deduplicateOnline = '与在线曲库去重';
  static const clearLocalFilter = '清除筛选';
  static const sortAndFilter = '排序与筛选';
  static const folderEmpty = '此文件夹中没有可播放的音乐';
  static String scanDetails(
    int parsed,
    int reused,
    int removed,
    int milliseconds,
  ) => '本次解析 $parsed · 复用 $reused · 移除 $removed · ${milliseconds}ms';
  static String localTotal(int count) => '共 $count 首';
  static String sortNamed(String name) => '排序 · $name';
  static String localFiltered(int matched, int total) =>
      '筛选后 $matched / $total 首';
}
