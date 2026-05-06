#ifndef HAND_TRACKING_H
#define HAND_TRACKING_H

#include <vector>
#include <string>
#include <memory>
#include "opencv2/opencv.hpp"
#ifdef _WIN32
    #include <onnxruntime_cxx_api.h>
#else
    #include "onnxruntime/onnxruntime_cxx_api.h"
#endif // 



// 锚点数据结构
struct Anchor {
    float cx;
    float cy;
    float w;
    float h;
};

// 掌部检测结果
struct PalmDetection {
    cv::Rect2f bbox;
    std::vector<cv::Point2f> keypoints;  // 7个关键点
    float score;
    bool valid = false;
};

// 手部关键点检测结果
struct HandLandmark {
    std::vector<cv::Point3f> landmarks;  // 21个关键点
    bool valid = false;
};

// 掌部检测器
class PalmDetector {
public:
    PalmDetector(const std::string& model_path, 
                 const std::vector<Anchor>& anchors,
                 const cv::Size& input_size = cv::Size(192, 192),
                 float score_thresh = 0.5f);
    
    ~PalmDetector();
    
    PalmDetection detect(const cv::Mat& image_bgr);
    
private:
    cv::Mat preprocess(const cv::Mat& image_bgr, float& scale, 
                       cv::Point2f& pad_bias) const;
    
    cv::Size input_size_;
    std::vector<Anchor> anchors_;
    float score_thresh_;
    
    Ort::Env env_;
    Ort::Session session_;
    std::vector<const char*> input_names_;
    std::vector<const char*> output_names_;
    // storage for input/output name strings to keep pointers valid
    std::vector<std::string> input_name_strs_;
    std::vector<std::string> output_name_strs_;
    std::vector<int64_t> input_shape_;

    // (use default ONNX Runtime C++ API initialization)
};

// 手部关键点检测器
class HandLandmarkDetector {
public:
    HandLandmarkDetector(const std::string& model_path,
                         const cv::Size& input_size = cv::Size(224, 224));
    
    ~HandLandmarkDetector();
    
    HandLandmark infer(const cv::Mat& image_bgr,
                       const cv::Rect2f& palm_bbox,
                       const std::vector<cv::Point2f>& palm_kps);
    
private:
    struct PreprocessResult {
        cv::Mat blob;
        std::vector<cv::Point2f> rotated_palm_bbox;
        float angle;
        cv::Mat rotation_matrix;
        cv::Point2f pad_bias;
    };
    struct CropResult {
        cv::Mat image;
        std::vector<cv::Point2f> palm_bbox;
        cv::Point2f bias;
    };
    struct PostprocessResult {
        std::vector<cv::Point2f> bbox;  // [top-left, bottom-right]
        std::vector<cv::Point3f> landmarks;  // 21 landmarks (x, y, z)
        std::vector<cv::Point3f> world_landmarks;  // 21 world landmarks
        float handedness;  // 0 for left, 1 for right
        float confidence;
    };
    
    PreprocessResult preprocess(const cv::Mat& image,
                               const cv::Rect2f& palm_box,
                               const std::vector<cv::Point2f>& palm_kps) const;
    
    CropResult cropAndPadFromPalm(const cv::Mat& image,
                               const std::vector<cv::Point2f>& palm_bbox,
                               bool for_rotation) const;

    PostprocessResult postprocess(const std::vector<Ort::Value>& outputs,
        const std::vector<cv::Point2f>& rotated_palm_bbox,
        float angle,
        const cv::Mat& rotation_matrix,
        const cv::Point2f& pad_bias) const;
    
    cv::Size input_size_;
    
    Ort::Env env_;
    Ort::Session session_;
    std::vector<const char*> input_names_;
    std::vector<const char*> output_names_;
    // storage for input/output name strings to keep pointers valid
    std::vector<std::string> input_name_strs_;
    std::vector<std::string> output_name_strs_;

    // (use default ONNX Runtime C++ API initialization)
};

// 工具函数
namespace HandTrackingUtils {
    std::vector<Anchor> loadAnchors(const std::string& csv_path);
    
    cv::Mat letterboxImage(const cv::Mat& image,
                          const cv::Size& target_size,
                          float& scale,
                          cv::Point2f& pad_bias);
    
    float sigmoid(float x);
    
    void drawLandmarks(cv::Mat& image,
                      const std::vector<cv::Point2f>& landmarks,
                      const cv::Scalar& color = cv::Scalar(0, 255, 0),
                      int radius = 3);
    
    void drawPalmDetection(cv::Mat& image,
                          const PalmDetection& detection);
    
    void drawHandLandmarks(cv::Mat& image,
                          const HandLandmark& landmarks);

    cv::Mat cropFingertipRegion(const cv::Mat& src,
                                const HandLandmark& landmarks,
                                float crop_ratio = 0.25f,
                                float tip_position_ratio = 0.8f);
}

#endif // HAND_TRACKING_H