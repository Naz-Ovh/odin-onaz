// wl_data_device clipboard protocol opcodes (Wayland spec values).
// The platform backend owns the policy (which mime, when to read);
// these constants are the shared wire facts.
package wayland

// Interface names.
WL_DATA_DEVICE_MANAGER_INTERFACE :: "wl_data_device_manager"
WL_DATA_SOURCE_INTERFACE :: "wl_data_source"
WL_DATA_OFFER_INTERFACE :: "wl_data_offer"
WL_DATA_DEVICE_INTERFACE :: "wl_data_device"

// wl_data_device_manager requests.
WL_DATA_DEVICE_MANAGER_REQUEST_CREATE_DATA_SOURCE :: 0
WL_DATA_DEVICE_MANAGER_REQUEST_GET_DATA_DEVICE :: 1
WL_DATA_DEVICE_MANAGER_REQUEST_DESTROY :: 2
WL_DATA_DEVICE_MANAGER_REQUEST_RELEASE :: 2

// wl_data_source requests. SET_ACTIONS exists since version 2;
// this backend binds version 1 and never sends it.
WL_DATA_SOURCE_REQUEST_OFFER :: 0
WL_DATA_SOURCE_REQUEST_DESTROY :: 1
WL_DATA_SOURCE_REQUEST_SET_ACTIONS :: 2

// wl_data_source events. The last three exist since
// version 3.
WL_DATA_SOURCE_EVENT_TARGET :: 0
WL_DATA_SOURCE_EVENT_SEND :: 1
WL_DATA_SOURCE_EVENT_CANCELLED :: 2
WL_DATA_SOURCE_EVENT_DND_DROP_PERFORMED :: 3
WL_DATA_SOURCE_EVENT_DND_FINISHED :: 4
WL_DATA_SOURCE_EVENT_ACTION :: 5

// wl_data_offer requests.
WL_DATA_OFFER_REQUEST_ACCEPT :: 0
WL_DATA_OFFER_REQUEST_RECEIVE :: 1
WL_DATA_OFFER_REQUEST_DESTROY :: 2
WL_DATA_OFFER_REQUEST_FINISH :: 3
WL_DATA_OFFER_REQUEST_SET_ACTIONS :: 4

// wl_data_offer events.
WL_DATA_OFFER_EVENT_OFFER :: 0
WL_DATA_OFFER_EVENT_SOURCE_ACTIONS :: 1
WL_DATA_OFFER_EVENT_ACTION :: 2

// wl_data_device requests. There is no destroy request;
// RELEASE exists since version 2. The backend binds
// version 3 (for wl_data_offer.finish) and releases at
// teardown.
WL_DATA_DEVICE_REQUEST_START_DRAG :: 0
WL_DATA_DEVICE_REQUEST_SET_SELECTION :: 1
WL_DATA_DEVICE_REQUEST_RELEASE :: 2

// wl_data_device events.
WL_DATA_DEVICE_EVENT_DATA_OFFER :: 0
WL_DATA_DEVICE_EVENT_ENTER :: 1
WL_DATA_DEVICE_EVENT_LEAVE :: 2
WL_DATA_DEVICE_EVENT_MOTION :: 3
WL_DATA_DEVICE_EVENT_DROP :: 4
WL_DATA_DEVICE_EVENT_SELECTION :: 5