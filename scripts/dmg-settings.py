"""Finder layout for scripts/build-dmg.sh. Read by dmgbuild at packaging time only."""
import os

application = defines['app']
appname = os.path.basename(application)
format = 'UDZO'
filesystem = 'HFS+'
files = [application]
symlinks = {'Applications': '/Applications'}
icon = os.path.join(application, 'Contents', 'Resources', 'ShelfIcon.icns')
background = defines['background']
window_rect = ((180, 160), (640, 300))
icon_locations = {appname: (160, 177), 'Applications': (480, 177)}
icon_size = 92
text_size = 14
label_pos = 'bottom'
arrange_by = None
scroll_position = (0, 0)
default_view = 'icon-view'
show_icon_preview = True
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
