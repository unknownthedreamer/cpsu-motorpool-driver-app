import '../services/offline_trips.dart';
import '../services/auth_service.dart';
import '../widgets/app_notification.dart';
import '../widgets/skeleton_widgets.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'package:open_filex/open_filex.dart';

import '../services/trip_service.dart';
import '../widgets/interaction_loading_overlay.dart';

class Trip {
  const Trip({
    required this.id,
    required this.route,
    required this.date,
    required this.distance,
    required this.duration,
    required this.status,
    required this.movements,
  });

  final String id;
  final String route;
  final String date;
  final String distance;
  final String duration;
  final String status;
  final List<Map<String, dynamic>> movements;
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> with WidgetsBindingObserver {
  static const Color green = AppColors.primary;
  static const Color softGreen = AppColors.mint;
  static const Color textColor = AppColors.navy;
  static const Color borderColor = AppColors.border;
  static const Color lightBg = AppColors.background;

  static const List<String> _filters = [
    'All time',
    'This month',
    'Last 3 months',
  ];

  String _selectedFilter = 'All time';
  bool _isLoading = true;
  bool _isPageVisible = true;
  bool _isRefreshRunning = false;
  final bool _isDialogOpen = false;
  final Set<String> _downloadingTripIds = {};
  List<Trip> _trips = [];
  Timer? _refreshTimer;

  // Search and pagination state
  final _searchController = TextEditingController();
  String _searchQuery = '';
  Timer? _searchDebounce;
  int _currentPage = 1;
  int _lastPage = 1;
  int _totalRecords = 0;
  final int _perPage = 20;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadTrips();
    _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted || !_isPageVisible || _isDialogOpen || _isRefreshRunning) {
        return;
      }
      _loadTrips(background: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isPageVisible = true;
      if (!_isRefreshRunning) {
        _loadTrips(background: true);
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _isPageVisible = false;
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _searchDebounce?.cancel();
    _searchController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _loadTrips({bool background = false}) async {
    if (background) {
      if (_isRefreshRunning || !mounted || !_isPageVisible || _isDialogOpen) {
        return;
      }
      _isRefreshRunning = true;
    } else if (mounted) {
      setState(() => _isLoading = true);
    }

    try {
      final token = await AuthService.getToken();
      final rawTrips = await TripService.getMyTrips(
        status: 'completed',
        search: _searchQuery.isEmpty ? null : _searchQuery,
        page: _currentPage,
        perPage: _perPage,
      );
      if (token != null) {
        unawaited(
          OfflineTrips.instance.cacheCompletedTrips(rawTrips, token).catchError(
            (Object _) {
              // Secure cache availability should not block the online history.
            },
          ),
        );
      }
      final nextTrips = rawTrips.map(_tripFromApi).toList();

      // For now, set simple pagination values since backend returns list
      // TODO: Update when backend returns paginated response with metadata
      _totalRecords = nextTrips.length;
      _lastPage = 1;

      if (!mounted) return;
      if (!background || _hasTripsChanged(nextTrips)) {
        setState(() {
          _trips = nextTrips;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (background) return;
      if (!mounted) return;
      setState(() {
        _trips = [];
        _isLoading = false;
      });
    } finally {
      if (background) {
        _isRefreshRunning = false;
      }
    }
  }

  void _onSearchChanged(String value) {
    setState(() {
      _searchQuery = value;
      _currentPage = 1;
    });
    _loadTrips();
  }

  void _goToPage(int page) {
    if (page < 1 || page > _lastPage) return;
    setState(() => _currentPage = page);
    _loadTrips();
  }

  void _nextPage() {
    if (_currentPage < _lastPage) {
      _goToPage(_currentPage + 1);
    }
  }

  void _previousPage() {
    if (_currentPage > 1) {
      _goToPage(_currentPage - 1);
    }
  }

  bool _hasTripsChanged(List<Trip> nextTrips) {
    if (_trips.length != nextTrips.length) return true;
    for (var i = 0; i < nextTrips.length; i++) {
      final current = _trips[i];
      final next = nextTrips[i];
      if (current.id != next.id ||
          current.route != next.route ||
          current.date != next.date ||
          current.distance != next.distance ||
          current.duration != next.duration ||
          current.status != next.status) {
        return true;
      }
    }
    return false;
  }

  Trip _tripFromApi(Map<String, dynamic> data) {
    final origin = (data['origin'] ?? '').toString();
    final destination = (data['destination'] ?? '').toString();
    final departure = DateTime.tryParse(
      data['scheduled_departure']?.toString() ?? '',
    );
    final distance = data['total_distance']?.toString() ?? '0';
    return Trip(
      id: (data['id'] ?? '').toString(),
      route: '$origin to $destination',
      date: departure == null ? '—' : _formatDate(departure.toLocal()),
      distance: '$distance km',
      duration: '—',
      status: 'Completed',
      movements:
          (data['movements'] is List ? data['movements'] as List : const [])
              .whereType<Map>()
              .map((movement) => Map<String, dynamic>.from(movement))
              .toList(),
    );
  }

  String _formatDate(DateTime date) =>
      '${_month(date.month)} ${date.day}, ${date.year}';

  String _month(int month) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return months[month - 1];
  }

  @override
  Widget build(BuildContext context) {
    final filteredTrips = _searchQuery.trim().isEmpty
        ? _trips
        : _trips.where((trip) {
            final query = _searchQuery.trim().toLowerCase();
            final route = trip.route.toLowerCase();
            final date = trip.date.toLowerCase();
            final distance = trip.distance.toLowerCase();
            final duration = trip.duration.toLowerCase();
            final status = trip.status.toLowerCase();

            return route.contains(query) ||
                date.contains(query) ||
                distance.contains(query) ||
                duration.contains(query) ||
                status.contains(query);
          }).toList();

    return Stack(
      fit: StackFit.expand,
      children: [
        Scaffold(
          backgroundColor: lightBg,
          appBar: AppBar(
            elevation: 0,
            backgroundColor: AppColors.glassFill,
            foregroundColor: AppColors.navy,
            surfaceTintColor: Colors.transparent,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              'Trip History ($_totalRecords)',
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
            centerTitle: true,
          ),
          body: ShellAtmosphere(
            child: SafeArea(
              child: Column(
                children: [
                  _buildFilterRow(),
                  const SizedBox(height: 4),
                  _buildSearchBar(),
                  Expanded(
                    child: _isLoading
                        ? ListView.builder(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                            itemCount: 5,
                            itemBuilder: (context, index) =>
                                SkeletonWidgets.tripCard(),
                          )
                        : filteredTrips.isEmpty
                        ? _buildEmptyState()
                        : _buildTripList(),
                  ),
                  if (_lastPage > 1) _buildPaginationControls(),
                ],
              ),
            ),
          ),
        ),
        if (_downloadingTripIds.isNotEmpty)
          const InteractionLoadingOverlay(
            message: 'Downloading trip ticket...',
          ),
      ],
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        borderRadius: 12,
        child: Row(
          children: [
            const Icon(Icons.search, color: AppColors.mutedDark, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _searchController,
                onChanged: (value) {
                  _searchDebounce?.cancel();
                  _searchDebounce = Timer(
                    const Duration(milliseconds: 500),
                    () {
                      if (mounted) _onSearchChanged(value);
                    },
                  );
                },
                decoration: const InputDecoration(
                  hintText: 'Search trips...',
                  hintStyle: TextStyle(
                    fontSize: 13,
                    color: AppColors.mutedDark,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
                style: const TextStyle(fontSize: 14),
              ),
            ),
            if (_searchQuery.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () {
                  _searchDebounce?.cancel();
                  _searchController.clear();
                  _onSearchChanged('');
                },
                tooltip: 'Clear search',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaginationControls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        borderRadius: 12,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Page $_currentPage of $_lastPage',
              style: const TextStyle(fontSize: 12, color: AppColors.mutedDark),
            ),
            Row(
              children: [
                IconButton(
                  onPressed: _currentPage > 1 ? _previousPage : null,
                  icon: const Icon(Icons.chevron_left, size: 22),
                  tooltip: 'Previous page',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  onPressed: _currentPage < _lastPage ? _nextPage : null,
                  icon: const Icon(Icons.chevron_right, size: 22),
                  tooltip: 'Next page',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterRow() {
    return GlassCard(
      padding: EdgeInsets.zero,
      borderRadius: 16,
      child: SizedBox(
        height: 68,
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          scrollDirection: Axis.horizontal,
          itemCount: _filters.length,
          separatorBuilder: (context, index) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final filter = _filters[index];
            final selected = filter == _selectedFilter;
            return FilterChip(
              label: Text(filter),
              selected: selected,
              showCheckmark: false,
              labelStyle: TextStyle(
                color: selected ? Colors.white : AppColors.mutedDark,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
              backgroundColor: AppColors.glassFill,
              selectedColor: green,
              side: BorderSide(color: selected ? green : borderColor),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              onSelected: (value) {
                setState(() => _selectedFilter = filter);
                // TODO: Apply the selected date range when history filtering is connected.
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildTripList() {
    final filteredTrips = _searchQuery.trim().isEmpty
        ? _trips
        : _trips.where((trip) {
            final query = _searchQuery.trim().toLowerCase();
            final route = trip.route.toLowerCase();
            final date = trip.date.toLowerCase();
            final distance = trip.distance.toLowerCase();
            final duration = trip.duration.toLowerCase();
            final status = trip.status.toLowerCase();

            return route.contains(query) ||
                date.contains(query) ||
                distance.contains(query) ||
                duration.contains(query) ||
                status.contains(query);
          }).toList();

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      itemCount: filteredTrips.length,
      itemBuilder: (context, index) => _buildTripCard(filteredTrips[index]),
    );
  }

  Widget _buildTripCard(Trip trip) {
    return GlassCard(
      padding: EdgeInsets.zero,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildCompletedBadge(),
                const Icon(Icons.check_circle_outline, color: green),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              trip.route,
              style: const TextStyle(
                color: textColor,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Divider(height: 1, color: borderColor),
            ),
            Row(
              children: [
                _buildTripDetail('Date', trip.date),
                _buildColumnDivider(),
                _buildTripDetail('Distance (km)', trip.distance),
                _buildColumnDivider(),
                _buildTripDetail('Duration', trip.duration),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _showTripDetails(trip),
                    icon: const Icon(Icons.visibility_outlined, size: 18),
                    label: const Text('View Details'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.black,
                      side: const BorderSide(color: green),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _downloadingTripIds.contains(trip.id)
                    ? null
                    : () => _downloadPdf(trip.id),
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('Download as PDF'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.black,
                  side: const BorderSide(color: green),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showTripDetails(Trip trip) async {
    String time(Map<String, dynamic> movement, String key) {
      final value = DateTime.tryParse('${movement[key] ?? ''}')?.toLocal();
      return value == null ? 'Not recorded' : _formatDateTime(value);
    }

    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(trip.route),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Status: ${trip.status}'),
              for (final movement in trip.movements) ...[
                const SizedBox(height: 10),
                Text(
                  'Movement ${movement['movement_no']}: ${movement['origin']} to ${movement['destination']}',
                ),
                Text('Departure: ${time(movement, 'actual_departure_at')}'),
                Text('Arrival: ${time(movement, 'actual_arrival_at')}'),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String _formatDateTime(DateTime value) =>
      '${_month(value.month)} ${value.day}, ${value.year} ${value.hour == 0 ? 12 : (value.hour > 12 ? value.hour - 12 : value.hour)}:${value.minute.toString().padLeft(2, '0')} ${value.hour >= 12 ? 'PM' : 'AM'}';

  Future<void> _downloadPdf(String tripId) async {
    if (_downloadingTripIds.contains(tripId)) return;

    setState(() => _downloadingTripIds.add(tripId));

    try {
      final response = await TripService.getTripTicket(int.parse(tripId));
      final file = File('${Directory.systemTemp.path}/trip_ticket_$tripId.pdf');
      await file.writeAsBytes(response.bodyBytes, flush: true);
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done && mounted) {
        AppNotification.show(
          context,
          const SnackBar(
            content: Text('No PDF viewer is available on this phone.'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        AppNotification.show(
          context,
          SnackBar(content: Text('Unable to download PDF: $error')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _downloadingTripIds.remove(tripId));
      }
    }
  }

  Widget _buildCompletedBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF777777)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Text(
        'COMPLETED',
        style: TextStyle(
          color: Color(0xFF777777),
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildTripDetail(String label, String value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFF7C7C7C),
              fontSize: 10,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: textColor,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildColumnDivider() {
    return Container(
      width: 1,
      height: 34,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      color: borderColor,
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: softGreen,
            ),
            child: const Icon(Icons.history_outlined, size: 44, color: green),
          ),
          const SizedBox(height: 16),
          const Text(
            'No completed trips yet',
            style: TextStyle(
              color: textColor,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
