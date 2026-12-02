import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/dashboard_stats.dart';
import '../models/lead_item.dart';
import '../models/user_profile.dart';
import '../services/api_service.dart';
import '../services/telephony_service.dart';
import 'lead_profile_dialog.dart';

class LeadsScreen extends StatefulWidget {
  final UserProfile user;

  const LeadsScreen({super.key, required this.user});

  @override
  State<LeadsScreen> createState() => _LeadsScreenState();
}

class _LeadsScreenState extends State<LeadsScreen> with WidgetsBindingObserver {
  final _api = ApiService();
  final _telephony = TelephonyService();
  final _searchController = TextEditingController();

  List<LeadItem> _leads = [];
  List<DashboardTeamMember> _teamMembers = [];
  String? _selectedRepId;
  bool _isLoading = true;
  bool _isDialingNext = false;
  String? _error;
  Timer? _autoSyncTimer;

  String _selectedFilter = 'all';
  final Map<String, String> _sortByTab = {}; // Independent sort order per tab
  String get _currentSortBy => _sortByTab[_selectedFilter] ?? 'newest';

  static const List<Map<String, String>> _defaultFilters = [
    {'id': 'all', 'label': 'All'},
    {'id': 'new', 'label': 'New'},
    {'id': 'interested', 'label': 'Interested 🔥'},
    {'id': 'connected', 'label': 'Connected'},
    {'id': 'callback', 'label': 'Callbacks'},
    {'id': 'demos', 'label': 'Demos'},
    {'id': 'demo_done', 'label': 'Demo Done'},
    {'id': 'deal', 'label': 'In Deal'},
    {'id': 'rnr', 'label': 'RNR'},
    {'id': 'rnr_1', 'label': 'RNR 1'},
    {'id': 'rnr_2', 'label': 'RNR 2'},
    {'id': 'rnr_3', 'label': 'RNR 3'},
    {'id': 'rnr_4', 'label': 'RNR 4+'},
    {'id': 'already_using', 'label': 'Already Using'},
    {'id': 'future_requirement', 'label': 'Future Req'},
    {'id': 'already_purchased', 'label': 'Purchased Other'},
    {'id': 'not_interested', 'label': 'Not Interested'},
    {'id': 'invalid', 'label': 'Invalid'},
    {'id': 'won', 'label': 'Won 🏆'},
    {'id': 'lost', 'label': 'Lost'},
    {'id': 'other', 'label': 'Other'},
  ];

  late List<Map<String, String>> _statusFilters = List.from(_defaultFilters);

  bool _isLeadMatchingFilter(LeadItem l, String filterId) {
    if (filterId == 'all') return true;
    final rawStatus = l.status.toLowerCase().trim();
    final s = ((rawStatus == 'new' || rawStatus == 'uncontacted') && l.rnrCount > 0)
        ? 'rnr'
        : rawStatus;
    switch (filterId) {
      case 'new':
        return s == 'new' || s == 'uncontacted';
      case 'interested':
        return s == 'interested' || l.isInterested;
      case 'connected':
        return s == 'connected' || s == 'contacted';
      case 'callback':
        return s.contains('callback');
      case 'demos':
        return s.contains('demo') || l.isDemoDone;
      case 'demo_done':
        return s == 'demo_done' || l.isDemoDone;
      case 'deal':
        return s.contains('deal') || s == 'proposal_sent' || s == 'negotiation';
      case 'rnr':
        return s == 'rnr';
      case 'rnr_1':
        return s == 'rnr' && l.rnrCount == 1;
      case 'rnr_2':
        return s == 'rnr' && l.rnrCount == 2;
      case 'rnr_3':
        return s == 'rnr' && l.rnrCount == 3;
      case 'rnr_4':
        return s == 'rnr' && l.rnrCount >= 4;
      case 'already_using':
        return s == 'already_using' || s == 'already using';
      case 'future_requirement':
        return s == 'future_requirement' || s == 'future requirement';
      case 'already_purchased':
        return s == 'already_purchased' || s == 'already purchased';
      case 'not_interested':
        return s == 'not_interested' || s == 'not interested';
      case 'won':
        return s == 'won' || s == 'converted';
      case 'invalid':
        return s == 'invalid';
      case 'lost':
        return s == 'lost';
      case 'other':
        return !['new', 'uncontacted', 'interested', 'connected', 'contacted', 'rnr', 'won', 'converted', 'lost', 'not_interested', 'not interested', 'already_using', 'future_requirement', 'already_purchased', 'invalid'].contains(s) &&
             !s.contains('callback') && !s.contains('demo') && !s.contains('deal');
      default:
        return s == filterId;
    }
  }

  Future<void> _loadTabOrder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('leads_tab_order');
      if (saved != null && saved.isNotEmpty) {
        final map = {for (var f in _defaultFilters) f['id']!: f};
        final reordered = <Map<String, String>>[];
        for (var id in saved) {
          if (map.containsKey(id)) {
            reordered.add(map[id]!);
            map.remove(id);
            if (id == 'demos' && !saved.contains('demo_done') && map.containsKey('demo_done')) {
              reordered.add(map['demo_done']!);
              map.remove('demo_done');
            }
            if (id == 'rnr') {
              for (final subId in const ['rnr_1', 'rnr_2', 'rnr_3', 'rnr_4']) {
                if (!saved.contains(subId) && map.containsKey(subId)) {
                  reordered.add(map[subId]!);
                  map.remove(subId);
                }
              }
            }
          }
        }
        reordered.addAll(map.values);
        if (mounted) {
          setState(() {
            _statusFilters = reordered;
          });
        }
      }
    } catch (_) {}
  }

  int _parseEpoch(String? iso) {
    if (iso == null || iso.isEmpty) return 0;
    try {
      return DateTime.parse(iso).toUtc().millisecondsSinceEpoch;
    } catch (_) {
      return 0;
    }
  }

  String _getSortLabel(String code) {
    switch (code) {
      case 'oldest':
        return 'Oldest';
      case 'updated_desc':
        return 'Updated ↓';
      case 'updated_asc':
        return 'Updated ↑';
      case 'newest':
      default:
        return 'Newest';
    }
  }

  List<LeadItem> get _filteredLeads {
    final list = _selectedFilter == 'all'
        ? List<LeadItem>.from(_leads)
        : _leads.where((l) => _isLeadMatchingFilter(l, _selectedFilter)).toList();

    list.sort((a, b) {
      switch (_currentSortBy) {
        case 'oldest':
          final aTs = _parseEpoch(a.assignedAt ?? a.createdAt);
          final bTs = _parseEpoch(b.assignedAt ?? b.createdAt);
          return aTs.compareTo(bTs);
        case 'updated_desc':
          final aTs = _parseEpoch(a.updatedAt ?? a.createdAt);
          final bTs = _parseEpoch(b.updatedAt ?? b.createdAt);
          return bTs.compareTo(aTs);
        case 'updated_asc':
          final aTs = _parseEpoch(a.updatedAt ?? a.createdAt);
          final bTs = _parseEpoch(b.updatedAt ?? b.createdAt);
          return aTs.compareTo(bTs);
        case 'newest':
        default:
          final aTs = _parseEpoch(a.assignedAt ?? a.createdAt);
          final bTs = _parseEpoch(b.assignedAt ?? b.createdAt);
          return bTs.compareTo(aTs);
      }
    });

    return list;
  }

  int _getCountForFilter(String filterId) {
    if (filterId == 'all') return _leads.length;
    return _leads.where((l) => _isLeadMatchingFilter(l, filterId)).length;
  }

  @override
  void initState() {
    super.initState();
    if (widget.user.isManagerOrAbove) {
      _selectedRepId = widget.user.id;
      _loadTeamMembers();
    }
    WidgetsBinding.instance.addObserver(this);
    _loadTabOrder();
    _loadLeads();
    _telephony.checkAndRequestPermissions();
    _telephony.clearCallState();
    _api.flushOfflineQueue();
    _telephony.callCompletedNotifier.addListener(_onCallCompleted);

    // Auto-sync leads and offline queue every 60 seconds silently
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted) {
        _loadLeads(silent: true);
        _api.flushOfflineQueue();
      }
    });
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _telephony.callCompletedNotifier.removeListener(_onCallCompleted);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onCallCompleted() {
    if (mounted) _loadLeads(silent: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Active call & PostCallDialog handling is centralized in HomeShell
    if (state == AppLifecycleState.resumed && mounted) {
      _loadLeads(silent: true);
    }
  }

  Future<void> _loadTeamMembers() async {
    try {
      final stats = await _api.getDashboardStats(period: 'today');
      if (mounted && stats != null) {
        setState(() => _teamMembers = stats.teamMembers);
      }
    } catch (_) {}
  }

  Future<void> _dialNextAssignedLead() async {
    if (_isDialingNext) return;
    setState(() => _isDialingNext = true);
    try {
      final nextLead = await _api.getNextQueueLead();
      if (!mounted) return;
      if (nextLead == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No pending New/RNR leads assigned to you in queue')),
        );
        return;
      }
      await _startCall(nextLead);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to fetch next assigned lead')),
        );
      }
    } finally {
      if (mounted) setState(() => _isDialingNext = false);
    }
  }

  Future<void> _loadLeads({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final list = await _api.getLeads(
        search: _searchController.text,
        repId: widget.user.isManagerOrAbove ? _selectedRepId : null,
      );
      if (mounted) {
        setState(() {
          _leads = list;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _error = e.toString().replaceAll('Exception:', '').trim();
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _startCall(LeadItem lead) async {
    final launched = await _telephony.makeCall(
      rawPhone: lead.phoneNumber,
      leadId: lead.id,
    );
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not launch phone dialer')),
      );
    }
  }

  Future<void> _openWhatsApp(LeadItem lead) async {
    final pitch = TelephonyService.buildWAPitch(
      repName: widget.user.fullName,
      repEmail: widget.user.email,
      repPhone: widget.user.phoneNumber,
      contactName: lead.contactName,
      companyName: widget.user.tenantName,
      customTemplate: widget.user.whatsappPitchTemplate,
    );
    await _telephony.openWhatsApp(rawPhone: lead.phoneNumber, message: pitch);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scaffoldBg = isDark ? const Color(0xFF090D16) : const Color(0xFFF8FAFC);
    final appBarBg = isDark ? const Color(0xFF0F172A) : Colors.white;
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final inputBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);
    final inputBorderColor = isDark ? const Color(0xFF334155).withValues(alpha: 0.6) : const Color(0xFFCBD5E1);
    final hintColor = isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8);

    final filtered = _filteredLeads;

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        backgroundColor: appBarBg,
        elevation: 0,
        leading: Padding(
          padding: const EdgeInsets.all(11.0),
          child: Image.asset(
            'assets/images/icon.png',
            fit: BoxFit.contain,
          ),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.user.tenantName,
              style: const TextStyle(fontSize: 12, color: Color(0xFF10B981), fontWeight: FontWeight.bold),
            ),
            Text(
              'Assigned Calling Queue',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: titleColor),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: _isDialingNext ? null : _dialNextAssignedLead,
            icon: _isDialingNext
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF10B981)),
                  )
                : const Icon(Icons.phone_forwarded_rounded, size: 17, color: Color(0xFF10B981)),
            label: const Text(
              'Dial Next',
              style: TextStyle(color: Color(0xFF10B981), fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            icon: Icon(Icons.refresh, color: isDark ? Colors.white70 : const Color(0xFF475569)),
            onPressed: _loadLeads,
          ),
        ],
      ),
      body: Column(
        children: [
          // Search Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              onSubmitted: (_) => _loadLeads(),
              style: TextStyle(color: titleColor, fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Search leads by phone, company, or name...',
                hintStyle: TextStyle(color: hintColor, fontSize: 12),
                prefixIcon: Icon(Icons.search, color: hintColor, size: 20),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear, color: hintColor, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          _loadLeads();
                        },
                      )
                    : null,
                filled: true,
                fillColor: inputBg,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: inputBorderColor, width: 1),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: inputBorderColor, width: 1),
                ),
              ),
            ),
          ),

          // Manager / Admin Scope Selector (My Assigned Leads vs All Team / Rep)
          if (widget.user.isManagerOrAbove)
            _buildScopeBar(isDark, titleColor, hintColor, inputBg, inputBorderColor),

          // Horizontal Status Filter Chips Bar
          _buildFilterChips(isDark),

          // Leads Count Bar + Sort By
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _selectedFilter == 'all'
                      ? '${_leads.length} Leads Available'
                      : '${filtered.length} of ${_leads.length} Leads',
                  style: TextStyle(
                    color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                PopupMenuButton<String>(
                  key: ValueKey('sort_$_selectedFilter'),
                  initialValue: _currentSortBy,
                  tooltip: 'Sort leads',
                  onSelected: (val) => setState(() => _sortByTab[_selectedFilter] = val),
                  color: isDark ? const Color(0xFF1E293B) : Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: inputBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: inputBorderColor),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.sort, size: 14, color: Color(0xFF10B981)),
                        const SizedBox(width: 4),
                        Text(
                          _getSortLabel(_currentSortBy),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: titleColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  itemBuilder: (ctx) => const [
                    PopupMenuItem(
                      value: 'newest',
                      child: Text('Newest First', style: TextStyle(fontSize: 12)),
                    ),
                    PopupMenuItem(
                      value: 'oldest',
                      child: Text('Oldest First', style: TextStyle(fontSize: 12)),
                    ),
                    PopupMenuItem(
                      value: 'updated_desc',
                      child: Text('Recently Updated', style: TextStyle(fontSize: 12)),
                    ),
                    PopupMenuItem(
                      value: 'updated_asc',
                      child: Text('Oldest Updated', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Main List
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF10B981)),
                  )
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.cloud_off, color: Colors.redAccent, size: 40),
                              const SizedBox(height: 12),
                              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: isDark ? Colors.white70 : const Color(0xFF475569))),
                              const SizedBox(height: 16),
                              ElevatedButton(
                                onPressed: _loadLeads,
                                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF059669)),
                                child: const Text('Try Again'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : filtered.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.filter_list_off_rounded, color: hintColor, size: 44),
                                  const SizedBox(height: 10),
                                  Text(
                                    _selectedFilter == 'all'
                                        ? 'No leads assigned yet in this queue.'
                                        : 'No leads found in "${_statusFilters.firstWhere((f) => f['id'] == _selectedFilter)['label']}" filter.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: hintColor, fontSize: 13),
                                  ),
                                  if (_selectedFilter != 'all') ...[
                                    const SizedBox(height: 12),
                                    TextButton.icon(
                                      onPressed: () => setState(() => _selectedFilter = 'all'),
                                      icon: const Icon(Icons.clear_all, size: 16),
                                      label: const Text('Clear Filter', style: TextStyle(fontWeight: FontWeight.bold)),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _loadLeads,
                            color: const Color(0xFF10B981),
                            child: ListView.separated(
                              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                              padding: const EdgeInsets.all(16),
                              itemCount: filtered.length,
                              separatorBuilder: (context, index) => const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final lead = filtered[index];
                                return RepaintBoundary(child: _buildLeadCard(lead, isDark));
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChips(bool isDark) {
    return Container(
      height: 42,
      margin: const EdgeInsets.only(bottom: 6),
      child: ReorderableListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        buildDefaultDragHandles: false,
        itemCount: _statusFilters.length,
        onReorder: (oldIndex, newIndex) async {
          setState(() {
            if (newIndex > oldIndex) newIndex -= 1;
            final item = _statusFilters.removeAt(oldIndex);
            _statusFilters.insert(newIndex, item);
          });
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setStringList(
              'leads_tab_order',
              _statusFilters.map((f) => f['id']!).toList(),
            );
          } catch (_) {}
        },
        itemBuilder: (context, index) {
          final filter = _statusFilters[index];
          final filterId = filter['id']!;
          final isSelected = _selectedFilter == filterId;
          final count = _getCountForFilter(filterId);

          return ReorderableDelayedDragStartListener(
            key: ValueKey(filterId),
            index: index,
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                onTap: () {
                  setState(() {
                    _selectedFilter = filterId;
                  });
                },
                borderRadius: BorderRadius.circular(20),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? const Color(0xFF059669)
                        : isDark
                            ? const Color(0xFF1E293B)
                            : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isSelected
                          ? const Color(0xFF10B981)
                          : isDark
                              ? const Color(0xFF334155).withValues(alpha: 0.6)
                              : const Color(0xFFCBD5E1),
                      width: isSelected ? 1.4 : 1.0,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: const Color(0xFF10B981).withValues(alpha: 0.3),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        filter['label']!,
                        style: TextStyle(
                          color: isSelected
                              ? Colors.white
                              : isDark
                                  ? const Color(0xFFCBD5E1)
                                  : const Color(0xFF334155),
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? Colors.black.withValues(alpha: 0.25)
                              : isDark
                                  ? Colors.black.withValues(alpha: 0.2)
                                  : const Color(0xFFE2E8F0),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            color: isSelected
                                ? Colors.white
                                : isDark
                                    ? const Color(0xFF94A3B8)
                                    : const Color(0xFF64748B),
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _openLeadProfile(LeadItem lead) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LeadProfileDialog(
        lead: lead,
        user: widget.user,
        onLeadUpdated: (updated) {
          setState(() {
            final idx = _leads.indexWhere((l) => l.id == updated.id);
            if (idx != -1) {
              _leads[idx] = updated;
            }
          });
        },
      ),
    );
  }

  Widget _buildLeadCard(LeadItem lead, bool isDark) {
    final cardBg = isDark ? const Color(0xFF161F30) : Colors.white;
    final borderColor = isDark ? const Color(0xFF334155).withValues(alpha: 0.5) : const Color(0xFFE2E8F0);
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subtitleColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final editBtnBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);
    final editBtnBorder = isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1);
    final editBtnIcon = isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openLeadProfile(lead),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.05),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          lead.displayTitle,
                          style: TextStyle(
                            color: titleColor,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          lead.displaySubtitle,
                          style: TextStyle(
                            color: subtitleColor,
                            fontSize: 12,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (lead.formattedAssignedAt != null) ...[
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Icon(
                                Icons.access_time_rounded,
                                size: 11,
                                color: const Color(0xFF10B981),
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Assigned: ${lead.formattedAssignedAt}',
                                style: TextStyle(
                                  color: subtitleColor,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Row(
                    children: [
                      if (lead.status.toLowerCase() == 'rnr' ||
                          ((lead.status.toLowerCase() == 'new' || lead.status.toLowerCase() == 'uncontacted') &&
                              lead.rnrCount > 0))
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            lead.rnrCount > 0 ? 'RNR ×${lead.rnrCount}' : 'RNR',
                            style: const TextStyle(color: Colors.amber, fontSize: 10, fontWeight: FontWeight.bold),
                          ),
                        )
                      else ...[
                        if (lead.isDemoDone && lead.status.toLowerCase() != 'demo_done')
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.teal.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'DEMO DONE',
                              style: TextStyle(color: Colors.teal, fontSize: 10, fontWeight: FontWeight.bold),
                            ),
                          ),
                        if (lead.rnrCount > 0)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'RNR ×${lead.rnrCount}',
                              style: const TextStyle(color: Colors.amber, fontSize: 10, fontWeight: FontWeight.bold),
                            ),
                          ),
                        _buildLeadStatusBadge(lead.status),
                      ],
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Tags row
              if (lead.businessVertical != null || lead.serviceType != null) ...[
                Wrap(
                  spacing: 6,
                  children: [
                    if (lead.businessVertical != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF059669).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          lead.businessVertical!,
                          style: const TextStyle(color: Color(0xFF059669), fontSize: 10, fontWeight: FontWeight.w600),
                        ),
                      ),
                    if (lead.serviceType != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF3B82F6).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          lead.serviceType!,
                          style: const TextStyle(color: Color(0xFF2563EB), fontSize: 10, fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
              ],

              // Quick Action Buttons
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: ElevatedButton.icon(
                      onPressed: () => _startCall(lead),
                      icon: const Icon(Icons.call, size: 15),
                      label: const Text('Call SIM', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: OutlinedButton.icon(
                      onPressed: () => _openWhatsApp(lead),
                      icon: const Icon(Icons.chat_bubble_outline, size: 15, color: Color(0xFF10B981)),
                      label: const Text('WhatsApp', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF10B981))),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Color(0xFF10B981), width: 1.2),
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: editBtnBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: editBtnBorder),
                    ),
                    child: IconButton(
                      icon: Icon(Icons.edit_note_rounded, color: editBtnIcon, size: 20),
                      tooltip: 'View & Edit Lead',
                      onPressed: () => _openLeadProfile(lead),
                      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLeadStatusBadge(String status) {
    Color color = const Color(0xFF94A3B8);
    String label = status.replaceAll('_', ' ');

    final s = status.toLowerCase().trim();
    if (s == 'new' || s == 'uncontacted') {
      color = const Color(0xFF38BDF8);
      label = 'New';
    } else if (s.contains('callback')) {
      color = const Color(0xFF818CF8);
      label = 'Callback';
    } else if (s == 'demo_scheduled' || s == 'demo') {
      color = const Color(0xFFA855F7);
      label = 'Demo booked';
    } else if (s == 'demo_done') {
      color = const Color(0xFF14B8A6);
      label = 'DEMO DONE';
    } else if (s.contains('deal')) {
      color = const Color(0xFFF59E0B);
      label = 'IN DEAL';
    } else if (s == 'won' || s == 'converted') {
      color = const Color(0xFF10B981);
      label = 'WON 🏆';
    } else if (s == 'lost' || s == 'junk') {
      color = Colors.redAccent;
      label = 'LOST';
    } else if (s == 'rnr') {
      color = Colors.amber;
      label = 'RNR';
    } else if (s == 'invalid') {
      color = const Color(0xFFF43F5E);
      label = 'INVALID';
    } else if (s == 'not_interested') {
      color = const Color(0xFF64748B);
      label = 'NOT INTERESTED';
    } else if (s == 'already_using') {
      color = const Color(0xFF059669);
      label = 'ALREADY USING';
    } else if (s == 'already_purchased') {
      color = const Color(0xFFEA580C);
      label = 'PURCHASED OTHER';
    } else if (s == 'future_requirement') {
      color = const Color(0xFF0284C7);
      label = 'FUTURE REQ';
    } else if (s == 'interested') {
      color = const Color(0xFFEA580C);
      label = 'INTERESTED 🔥';
    } else if (s == 'contacted' || s == 'connected') {
      color = const Color(0xFF06B6D4);
      label = 'CONNECTED';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _buildScopeBar(
    bool isDark,
    Color titleColor,
    Color hintColor,
    Color inputBg,
    Color borderColor,
  ) {
    final isMine = _selectedRepId == widget.user.id;
    final isAll = _selectedRepId == null;
    final selectedMember = (!isMine && !isAll && _teamMembers.isNotEmpty)
        ? _teamMembers.where((m) => m.id == _selectedRepId).firstOrNull
        : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          _buildScopePill(
            label: 'My Leads',
            selected: isMine,
            isDark: isDark,
            onTap: () {
              if (!isMine) {
                setState(() => _selectedRepId = widget.user.id);
                _loadLeads();
              }
            },
          ),
          const SizedBox(width: 8),
          _buildScopePill(
            label: 'All Team',
            selected: isAll,
            isDark: isDark,
            onTap: () {
              if (!isAll) {
                setState(() => _selectedRepId = null);
                _loadLeads();
              }
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              onTap: () => _showTeamPickerModal(isDark, titleColor, hintColor),
              borderRadius: BorderRadius.circular(9),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: selectedMember != null
                      ? const Color(0xFF10B981).withValues(alpha: 0.14)
                      : inputBg,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: selectedMember != null
                        ? const Color(0xFF10B981)
                        : borderColor,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.person_search_rounded,
                      size: 14,
                      color: selectedMember != null ? const Color(0xFF10B981) : hintColor,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        selectedMember?.fullName ?? 'Filter Rep',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: selectedMember != null ? const Color(0xFF10B981) : titleColor,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Icon(Icons.arrow_drop_down_rounded, size: 16, color: hintColor),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScopePill({
    required String label,
    required bool selected,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF059669)
              : (isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9)),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected
                ? const Color(0xFF10B981)
                : (isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1)),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: selected
                ? Colors.white
                : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569)),
          ),
        ),
      ),
    );
  }

  void _showTeamPickerModal(bool isDark, Color titleColor, Color hintColor) {
    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF0F172A) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
              child: Row(
                children: [
                  Text(
                    'Select Team Member',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: titleColor),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: Icon(Icons.close, color: hintColor),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    leading: const Icon(Icons.person_pin_rounded, color: Color(0xFF10B981)),
                    title: Text('My Assigned Leads (${widget.user.fullName})', style: TextStyle(color: titleColor, fontSize: 14, fontWeight: FontWeight.w600)),
                    trailing: _selectedRepId == widget.user.id ? const Icon(Icons.check, color: Color(0xFF10B981)) : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      setState(() => _selectedRepId = widget.user.id);
                      _loadLeads();
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.groups_rounded, color: hintColor),
                    title: Text('All Team Leads', style: TextStyle(color: titleColor, fontSize: 14, fontWeight: FontWeight.w600)),
                    trailing: _selectedRepId == null ? const Icon(Icons.check, color: Color(0xFF10B981)) : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      setState(() => _selectedRepId = null);
                      _loadLeads();
                    },
                  ),
                  const Divider(height: 1),
                  ..._teamMembers.map((m) => ListTile(
                        leading: CircleAvatar(
                          radius: 15,
                          backgroundColor: const Color(0xFF10B981).withValues(alpha: 0.15),
                          child: Text(
                            m.fullName.isNotEmpty ? m.fullName[0].toUpperCase() : 'R',
                            style: const TextStyle(color: Color(0xFF10B981), fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                        ),
                        title: Text(m.fullName, style: TextStyle(color: titleColor, fontSize: 14)),
                        subtitle: Text(m.role.replaceAll('_', ' '), style: TextStyle(color: hintColor, fontSize: 11)),
                        trailing: _selectedRepId == m.id ? const Icon(Icons.check, color: Color(0xFF10B981)) : null,
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() => _selectedRepId = m.id);
                          _loadLeads();
                        },
                      )),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

