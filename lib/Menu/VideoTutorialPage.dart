import 'package:flutter/material.dart';
import 'package:heroicons/heroicons.dart';
import 'package:http/http.dart' as http;
import 'package:maxmybill/Colors.dart';
import 'package:url_launcher/url_launcher.dart' as launcher;

class YouTubeVideoItem {
  final String videoId;
  final String title;
  final String url;
  final String thumbnailUrl;
  final DateTime? publishedAt;

  const YouTubeVideoItem({
    required this.videoId,
    required this.title,
    required this.url,
    required this.thumbnailUrl,
    this.publishedAt,
  });
}

class VideoTutorialPage extends StatefulWidget {
  final VoidCallback onBack;
  final String pageTitle;

  const VideoTutorialPage({
    super.key,
    required this.onBack,
    this.pageTitle = 'Tutorials',
  });

  @override
  State<VideoTutorialPage> createState() => _VideoTutorialPageState();
}

class _VideoTutorialPageState extends State<VideoTutorialPage> {
  static const String _channelHandleUrl = 'https://www.youtube.com/@maxmybill';
  static String? _cachedChannelId;
  static List<YouTubeVideoItem>? _cachedVideos;

  List<YouTubeVideoItem> _videos = [];
  bool _isLoading = true;
  String? _errorMessage;
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      final nextQuery = _searchCtrl.text.toLowerCase();
      if (nextQuery != _searchQuery) {
        setState(() {
          _searchQuery = nextQuery;
        });
      }
    });
    if (_cachedVideos != null && _cachedVideos!.isNotEmpty) {
      _videos = _cachedVideos!;
      _isLoading = false;
      _fetchChannelVideos(silent: true);
    } else {
      _fetchChannelVideos();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchChannelVideos({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      String? channelId = _cachedChannelId;
      if (channelId == null || channelId.isEmpty) {
        channelId = await _resolveChannelId();
        _cachedChannelId = channelId;
      }

      if (channelId == null || channelId.isEmpty) {
        throw Exception('Unable to find MAXmybill YouTube channel.');
      }

      final feedUri = Uri.parse(
        'https://www.youtube.com/feeds/videos.xml?channel_id=$channelId',
      );
      final response = await http.get(
        feedUri,
        headers: const {'User-Agent': 'Mozilla/5.0'},
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw Exception('Failed to load videos (HTTP ${response.statusCode}).');
      }

      final parsed = _parseAtomFeed(response.body);
      _cachedVideos = parsed;

      if (mounted) {
        setState(() {
          _videos = parsed;
          _isLoading = false;
          _errorMessage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          if (_videos.isEmpty) {
            _errorMessage = 'Could not load videos right now. Please check your internet connection and try again.';
          }
        });
      }
    }
  }

  Future<String?> _resolveChannelId() async {
    final response = await http.get(
      Uri.parse(_channelHandleUrl),
      headers: const {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
        'Accept-Language': 'en-US,en;q=0.9',
      },
    ).timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) return null;

    final body = response.body;
    final patterns = [
      RegExp(r'"channelId"\s*:\s*"(UC[a-zA-Z0-9_-]{22})"'),
      RegExp(r'channel_id=(UC[a-zA-Z0-9_-]{22})'),
      RegExp(r'"externalId"\s*:\s*"(UC[a-zA-Z0-9_-]{22})"'),
      RegExp(r'<meta\s+itemprop="identifier"\s+content="(UC[a-zA-Z0-9_-]{22})"'),
    ];

    for (final regex in patterns) {
      final match = regex.firstMatch(body);
      if (match != null && match.groupCount >= 1) {
        return match.group(1);
      }
    }
    return null;
  }

  List<YouTubeVideoItem> _parseAtomFeed(String xml) {
    final entries = RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(xml);
    final videoIdRegex = RegExp(r'<yt:videoId>([^<]+)</yt:videoId>');
    final titleRegex = RegExp(r'<title>([\s\S]*?)</title>');
    final linkRegex = RegExp(r'<link[^>]+href="([^"]+)"');
    final publishedRegex = RegExp(r'<published>([^<]+)</published>');

    final List<YouTubeVideoItem> result = [];
    for (final match in entries) {
      final entry = match.group(1) ?? '';
      final videoId = videoIdRegex.firstMatch(entry)?.group(1)?.trim();
      final rawTitle = titleRegex.firstMatch(entry)?.group(1)?.trim();
      if (videoId == null || videoId.isEmpty || rawTitle == null || rawTitle.isEmpty) {
        continue;
      }

      final url = linkRegex.firstMatch(entry)?.group(1)?.trim() ??
          'https://www.youtube.com/watch?v=$videoId';
      final publishedRaw = publishedRegex.firstMatch(entry)?.group(1)?.trim();
      final publishedAt = publishedRaw != null ? DateTime.tryParse(publishedRaw) : null;

      result.add(
        YouTubeVideoItem(
          videoId: videoId,
          title: _decodeXmlEntities(rawTitle),
          url: url,
          thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
          publishedAt: publishedAt,
        ),
      );
    }
    return result;
  }

  String _decodeXmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&#x27;', "'");
  }

  Future<void> _openUrl(String urlString) async {
    final uri = Uri.parse(urlString);
    try {
      final launched = await launcher.launchUrl(
        uri,
        mode: launcher.LaunchMode.externalApplication,
      );
      if (!launched) {
        await launcher.launchUrl(uri, mode: launcher.LaunchMode.platformDefault);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open video link'),
            backgroundColor: kErrorColor,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) widget.onBack();
      },
      child: Scaffold(
        backgroundColor: kGreyBg,
        appBar: AppBar(
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
          ),
          title: Text(
            widget.pageTitle,
            style: const TextStyle(
              color: kWhite,
              fontWeight: FontWeight.bold,
              fontSize: 16,
              fontFamily: 'NotoSans',
            ),
          ),
          backgroundColor: kPrimaryColor,
          centerTitle: true,
          elevation: 0,
          leading: IconButton(
            icon: const HeroIcon(HeroIcons.arrowLeft, color: kWhite, size: 18),
            onPressed: widget.onBack,
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _openUrl(_channelHandleUrl),
                child: Tooltip(
                  message: 'Open YouTube Channel',
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: kWhite,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(Icons.smart_display_rounded, color: Colors.red, size: 22),
                        SizedBox(width: 4),
                        HeroIcon(
                          HeroIcons.arrowTopRightOnSquare,
                          color: kPrimaryColor,
                          size: 14,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: kPrimaryColor),
            SizedBox(height: 16),
            Text(
              'Loading MAXmybill tutorials...',
              style: TextStyle(color: kBlack54, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null && _videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: kPrimaryColor.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: const HeroIcon(
                  HeroIcons.playCircle,
                  style: HeroIconStyle.solid,
                  size: 64,
                  color: kPrimaryColor,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: kBlack54, height: 1.5),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _fetchChannelVideos,
                    icon: const HeroIcon(HeroIcons.arrowPath, size: 16, color: kPrimaryColor),
                    label: const Text(
                      'Retry',
                      style: TextStyle(color: kPrimaryColor, fontWeight: FontWeight.w700),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: kPrimaryColor),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: () => _openUrl(_channelHandleUrl),
                    icon: const HeroIcon(HeroIcons.arrowTopRightOnSquare, size: 16, color: kWhite),
                    label: const Text(
                      'Watch on YouTube',
                      style: TextStyle(color: kWhite, fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: kPrimaryColor,
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text(
                'No tutorial videos found yet.',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kBlack87),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => _openUrl(_channelHandleUrl),
                icon: const HeroIcon(HeroIcons.arrowTopRightOnSquare, size: 16, color: kWhite),
                label: const Text(
                  'Visit @maxmybill on YouTube',
                  style: TextStyle(color: kWhite, fontWeight: FontWeight.w700),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kPrimaryColor,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final filteredVideos = _searchQuery.isEmpty
        ? _videos
        : _videos
            .where((v) => v.title.toLowerCase().contains(_searchQuery))
            .toList();

    return Column(
      children: [
        _buildSearchBar(),
        Expanded(
          child: RefreshIndicator(
            color: kPrimaryColor,
            onRefresh: () => _fetchChannelVideos(),
            child: filteredVideos.isEmpty
                ? ListView(
                    padding: const EdgeInsets.all(24),
                    children: const [
                      SizedBox(height: 60),
                      Center(
                        child: Text(
                          'No matching videos found.',
                          style: TextStyle(
                            fontSize: 14,
                            color: kBlack54,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: filteredVideos.length,
                    itemBuilder: (context, index) {
                      return _buildVideoCard(filteredVideos[index]);
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _searchCtrl,
        builder: (context, value, _) {
          final hasText = value.text.isNotEmpty;
          return TextField(
            controller: _searchCtrl,
            onChanged: (text) {
              final nextQuery = text.toLowerCase();
              if (nextQuery != _searchQuery) {
                setState(() {
                  _searchQuery = nextQuery;
                });
              }
            },
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
              color: kBlack87,
            ),
            decoration: InputDecoration(
              hintText: 'Search tutorials...',
              hintStyle: const TextStyle(color: kBlack54, fontSize: 14),
              prefixIcon: const Padding(
                padding: EdgeInsets.all(12),
                child: HeroIcon(
                  HeroIcons.magnifyingGlass,
                  color: kPrimaryColor,
                  size: 18,
                ),
              ),
              suffixIcon: hasText
                  ? IconButton(
                      icon: const HeroIcon(
                        HeroIcons.xMark,
                        color: kPrimaryColor,
                        size: 18,
                      ),
                      onPressed: () {
                        _searchCtrl.clear();
                        FocusScope.of(context).unfocus();
                      },
                    )
                  : null,
              filled: true,
              fillColor: kWhite,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: hasText ? kPrimaryColor : kGrey200,
                  width: hasText ? 1.5 : 1.0,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: hasText ? kPrimaryColor : kGrey200,
                  width: hasText ? 1.5 : 1.0,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: kPrimaryColor, width: 2.0),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVideoCard(YouTubeVideoItem video) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: kWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: kGrey200),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _openUrl(video.url),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Image.network(
                        video.thumbnailUrl,
                        width: 112,
                        height: 68,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 112,
                          height: 68,
                          color: Colors.red.withValues(alpha: 0.1),
                          child: const Icon(
                            Icons.play_circle_filled_rounded,
                            color: Colors.red,
                            size: 32,
                          ),
                        ),
                      ),
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: kWhite,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    video.title,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: kBlack87,
                      height: 1.35,
                      fontFamily: 'NotoSans',
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right_rounded, size: 20, color: kGrey400),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
